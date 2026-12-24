use std::collections::{HashMap, VecDeque};
use std::fmt::Display;
use std::fs::{self, File, Metadata, Permissions};
use std::io;
use std::iter;
use std::os::unix::fs::{FileExt, MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::pin::pin;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::task::Poll;
use std::time::{Duration, SystemTime};

use bytes::Bytes;
use futures_util::future::{self, OptionFuture};
use futures_util::stream::{self, Stream, StreamExt};
use lru::LruCache;
use rustix::fs::{AtFlags, CWD, Mode, OFlags};
use rustix::process::{self, Resource};
use rustix::system;
use tokio::sync::{Notify, watch};
use tokio::task::{self, JoinHandle};

use crate::Shutdown;
use crate::error::{CacheError, is_corrupt_io};
use crate::hash::CacheHash;

// --- [CONSTANTS] -----------------------------------------------------------------------

pub(crate) const BUFFER_BYTES: usize = 512 << 10;
const MTIME_TOUCH_INTERVAL: Duration = Duration::from_hours(1);
const PERSISTED_MODE: u32 = 0o400;
const MAX_PENDING_UPLOADS: usize = 4096;

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Identity {
    inode: u64,
    size: u64,
}

impl From<&Metadata> for Identity {
    fn from(metadata: &Metadata) -> Self {
        Self {
            inode: metadata.ino(),
            size: metadata.len(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Entry {
    identity: Identity,
    persisted: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Slot {
    Staging(Option<u64>),
    Writer(Entry),
    Unpersisted(Identity),
    Evictor(Option<Entry>),
}

#[derive(Debug, Clone, Copy)]
struct CapacityLimits {
    capacity: u64,
    object: u64,
    dirty_bytes: u64,
    dirty_entries: usize,
}

impl CapacityLimits {
    fn from_space(space: Option<(u64, u64)>, usage: u64) -> Self {
        space.map_or(
            Self {
                capacity: u64::MAX,
                object: u64::MAX / 20,
                dirty_bytes: u64::MAX / 20 * 16,
                dirty_entries: MAX_PENDING_UPLOADS,
            },
            |(available_bytes, available_inodes)| {
                let capacity = usage.midpoint(available_bytes);
                Self {
                    capacity,
                    object: capacity / 20,
                    dirty_bytes: capacity / 20 * 16,
                    dirty_entries: usize::try_from(available_inodes / 2)
                        .map_or(MAX_PENDING_UPLOADS, |inodes| {
                            inodes.min(MAX_PENDING_UPLOADS)
                        })
                        .max(1),
                }
            },
        )
    }
}

#[derive(Debug, Clone, Copy)]
pub(crate) struct WriteLimits {
    pub(crate) object: u64,
    pub(crate) dirty: u64,
}

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone)]
pub(crate) struct Object {
    file: Arc<File>,
    identity: Identity,
    head: Bytes,
}

impl Object {
    fn read(file: Arc<File>) -> io::Result<Self> {
        let metadata = file.metadata()?;
        let identity = Identity::from(&metadata);
        let head = read_chunk(&file, 0, identity.size)?;
        _ = metadata
            .modified()
            .ok()
            .and_then(|modified| modified.elapsed().ok())
            .is_some_and(|age| age >= MTIME_TOUCH_INTERVAL)
            .then(|| file.set_modified(SystemTime::now()));
        Ok(Self {
            file,
            identity,
            head,
        })
    }

    pub(crate) const fn size(&self) -> u64 {
        self.identity.size
    }
}

#[derive(Debug)]
struct Index {
    idle: LruCache<CacheHash, Identity>,
    owned: HashMap<CacheHash, Slot>,
    damaged: VecDeque<CacheHash>,
    total_bytes: u64,
    unpersisted_bytes: u64,
    unpersisted_entries: usize,
}

impl Index {
    fn find(&mut self, hash: &CacheHash) -> Option<Identity> {
        match self.owned.get(hash) {
            Some(Slot::Writer(entry)) => Some(entry.identity),
            Some(Slot::Unpersisted(identity)) => Some(*identity),
            Some(Slot::Staging(_) | Slot::Evictor(_)) => None,
            None => self.idle.get(hash).copied(),
        }
    }

    fn reserve(
        &mut self,
        hash: &CacheHash,
        incoming: Option<u64>,
        space: Option<(u64, u64)>,
    ) -> Poll<Result<(), CacheError>> {
        match self.owned.get(hash) {
            Some(Slot::Evictor(_)) => Poll::Pending,
            Some(_) => Poll::Ready(Err(CacheError::Conflict)),
            None if self.idle.contains(hash) => Poll::Ready(Err(CacheError::Conflict)),
            None => {
                if let Some(size) = incoming {
                    let limits = CapacityLimits::from_space(space, self.total_bytes);
                    (size <= limits.object)
                        .then_some(())
                        .ok_or(CacheError::PayloadTooLarge)?;
                    let bytes = self.unpersisted_bytes.saturating_add(size);
                    (self.unpersisted_entries < limits.dirty_entries
                        && bytes <= limits.dirty_bytes)
                        .then_some(())
                        .ok_or(CacheError::Overloaded)?;
                    self.unpersisted_entries += 1;
                    self.unpersisted_bytes = bytes;
                }
                self.owned.insert(hash.clone(), Slot::Staging(incoming));
                Poll::Ready(Ok(()))
            }
        }
    }

    fn reserved_bytes(&self, hash: &CacheHash) -> u64 {
        match self.owned.get(hash) {
            Some(Slot::Staging(Some(reserved))) => *reserved,
            _ => 0,
        }
    }

    fn claim_unpersisted(
        &mut self,
        hash: &CacheHash,
        size: u64,
        dirty_bytes: u64,
    ) -> Result<(), CacheError> {
        match self.owned.get_mut(hash) {
            Some(Slot::Staging(Some(reserved))) => {
                let next = (self.unpersisted_bytes - *reserved).saturating_add(size);
                (next <= dirty_bytes)
                    .then(|| {
                        self.unpersisted_bytes = next;
                        *reserved = size;
                    })
                    .ok_or(CacheError::Overloaded)
            }
            _ => Ok(()),
        }
    }

    fn commit(&mut self, hash: &CacheHash, entry: Entry) -> Option<u64> {
        if let Some(slot) = self.owned.get_mut(hash) {
            if let Slot::Staging(Some(reserved)) = *slot {
                self.unpersisted_bytes = self.unpersisted_bytes - reserved + entry.identity.size;
            }
            *slot = Slot::Writer(entry);
            self.total_bytes += entry.identity.size;
        }
        (!entry.persisted && !self.idle.is_empty()).then_some(self.total_bytes)
    }

    fn mark_persisted(&mut self, hash: &CacheHash) {
        if let Some(Slot::Writer(entry)) = self.owned.get_mut(hash)
            && !entry.persisted
        {
            entry.persisted = true;
            self.unpersisted_bytes -= entry.identity.size;
            self.unpersisted_entries -= 1;
        }
    }

    fn settle_removed(&mut self, hash: &CacheHash) {
        if let Some(slot) = self.owned.get_mut(hash) {
            let removed = match *slot {
                Slot::Writer(entry) => {
                    *slot = Slot::Evictor(None);
                    Some(entry)
                }
                Slot::Evictor(entry) => {
                    *slot = Slot::Evictor(None);
                    entry
                }
                Slot::Staging(_) | Slot::Unpersisted(_) => None,
            };
            if let Some(entry) = removed {
                self.total_bytes -= entry.identity.size;
                if !entry.persisted {
                    self.unpersisted_bytes -= entry.identity.size;
                    self.unpersisted_entries -= 1;
                }
            }
        }
    }

    fn release(&mut self, hash: &CacheHash) -> Option<u64> {
        match self.owned.remove(hash)? {
            Slot::Staging(Some(reserved)) => {
                self.unpersisted_bytes -= reserved;
                self.unpersisted_entries -= 1;
                None
            }
            Slot::Staging(None) | Slot::Evictor(None) => None,
            Slot::Writer(entry) if entry.persisted => {
                self.idle.put(hash.clone(), entry.identity);
                Some(self.total_bytes)
            }
            Slot::Evictor(Some(entry)) if entry.persisted => {
                self.idle.put(hash.clone(), entry.identity);
                None
            }
            Slot::Writer(Entry { identity, .. })
            | Slot::Evictor(Some(Entry { identity, .. }))
            | Slot::Unpersisted(identity) => {
                self.owned.insert(hash.clone(), Slot::Unpersisted(identity));
                None
            }
        }
    }

    fn withdraw_capacity(&mut self, target: u64) -> Option<CacheHash> {
        (self.total_bytes > target)
            .then(|| self.idle.pop_lru())
            .flatten()
            .map(|(hash, identity)| {
                self.owned.insert(
                    hash.clone(),
                    Slot::Evictor(Some(Entry {
                        identity,
                        persisted: true,
                    })),
                );
                hash
            })
    }

    fn withdraw_damaged(&mut self, hash: &CacheHash, damaged: Identity) -> bool {
        let withdrawn = match self.owned.get_mut(hash) {
            Some(slot @ Slot::Unpersisted(_)) if *slot == Slot::Unpersisted(damaged) => {
                *slot = Slot::Evictor(Some(Entry {
                    identity: damaged,
                    persisted: false,
                }));
                true
            }
            None if self.idle.peek(hash) == Some(&damaged) => {
                _ = self.idle.pop_entry(hash);
                self.owned.insert(
                    hash.clone(),
                    Slot::Evictor(Some(Entry {
                        identity: damaged,
                        persisted: true,
                    })),
                );
                true
            }
            Some(_) | None => false,
        };
        _ = withdrawn.then(|| self.damaged.push_back(hash.clone()));
        withdrawn
    }
}

// --- [SERVICES] ------------------------------------------------------------------------

#[derive(Debug)]
pub(crate) struct Reservation {
    cache: Arc<DiskCache>,
    hash: CacheHash,
}

impl Reservation {
    pub(crate) const fn hash(&self) -> &CacheHash {
        &self.hash
    }

    pub(crate) fn path(&self) -> PathBuf {
        self.hash.object_path(&self.cache.root)
    }

    pub(crate) async fn is_corrupt(&self, expected_size: u64) -> bool {
        let path = self.path();
        task::spawn_blocking(move || match fs::metadata(path) {
            Ok(meta) => !meta.is_file() || meta.len() != expected_size,
            Err(error) => error.kind() == io::ErrorKind::NotFound,
        })
        .await
        .unwrap_or(false)
    }

    pub(crate) async fn commit(self, file: Arc<File>, persisted: bool) -> Result<Self, CacheError> {
        task::spawn_blocking(move || {
            let path = self.path();
            persisted
                .then(|| file.set_permissions(Permissions::from_mode(PERSISTED_MODE)))
                .transpose()?;
            file.sync_all()?;
            path.parent().map_or(Ok(()), fs::create_dir_all)?;
            let object = Identity::from(&file.metadata()?);
            let space = available_space(&self.cache.root);
            (!persisted)
                .then(|| {
                    let mut index = self.cache.index();
                    let limits = CapacityLimits::from_space(space, index.total_bytes);
                    index.claim_unpersisted(&self.hash, object.size, limits.dirty_bytes)
                })
                .transpose()?;
            rustix::fs::linkat(&*file, "", CWD, &path, AtFlags::EMPTY_PATH)
                .map_err(io::Error::from)?;
            let pressure = self.cache.index().commit(
                &self.hash,
                Entry {
                    identity: object,
                    persisted,
                },
            );
            _ = pressure.map(|usage| self.cache.relieve(space, usage));
            Ok(self)
        })
        .await?
    }

    pub(crate) async fn mark_persisted(&self) -> Result<(), CacheError> {
        let path = self.path();
        task::spawn_blocking(move || {
            fs::set_permissions(path, Permissions::from_mode(PERSISTED_MODE))
        })
        .await??;
        self.cache.index().mark_persisted(&self.hash);
        Ok(())
    }

    pub(crate) async fn discard_corrupt(self) {
        _ = task::spawn_blocking(move || self.evict()).await;
    }

    fn evict(self) -> bool {
        match fs::remove_file(self.path()) {
            Err(error) if error.kind() != io::ErrorKind::NotFound => {
                tracing::warn!(hash = %self.hash, %error, "failed to unlink evicted cache entry");
                false
            }
            _ => {
                self.cache.index().settle_removed(&self.hash);
                true
            }
        }
    }
}

impl Drop for Reservation {
    fn drop(&mut self) {
        let became_idle = self.cache.index().release(&self.hash);
        _ = became_idle.map(|usage| self.cache.relieve(available_space(&self.cache.root), usage));
        self.cache.released.notify_waiters();
    }
}

#[derive(Debug)]
pub(crate) struct DiskCache {
    root: PathBuf,
    index: Mutex<Index>,
    pressure: Notify,
    released: Notify,
}

impl DiskCache {
    pub(crate) fn body_limit() -> usize {
        let fd_budget = process::getrlimit(Resource::Nofile)
            .current
            .map_or(1024, |limit| usize::try_from(limit).unwrap_or(usize::MAX))
            .saturating_sub(128)
            / 2;
        let per_body = (BUFFER_BYTES as u64).saturating_mul(2);
        let mem_budget = usize::try_from(effective_memory() / 8 / per_body).unwrap_or(usize::MAX);
        fd_budget.min(mem_budget).max(16)
    }

    pub(crate) async fn load(
        root: PathBuf,
        shutdown: watch::Receiver<Shutdown>,
    ) -> Result<(Arc<Self>, Vec<(Reservation, u64)>, JoinHandle<()>), CacheError> {
        let (root, objects) = task::spawn_blocking(move || {
            fs::create_dir_all(&root)?;
            let mut objects = scan(&root)?;
            objects.sort_unstable_by_key(|(modified, ..)| *modified);
            Ok::<_, io::Error>((root, objects))
        })
        .await??;

        let total_bytes = objects.iter().map(|(_, _, object, _)| object.size).sum();
        let (persisted, unfinished): (Vec<_>, Vec<_>) =
            objects.into_iter().partition(|(.., persisted)| *persisted);
        let unpersisted_bytes = unfinished.iter().map(|(_, _, object, _)| object.size).sum();
        let unpersisted_entries = unfinished.len();
        tracing::info!(
            root = %root.display(),
            entries = persisted.len() + unpersisted_entries,
            unfinished = unpersisted_entries,
            total_bytes,
            "loaded local cache index"
        );
        let has_idle = !persisted.is_empty();
        let mut idle = LruCache::unbounded();
        for (_, hash, object, _) in persisted {
            idle.put(hash, object);
        }
        let owned = unfinished
            .iter()
            .map(|(_, hash, object, _)| {
                (
                    hash.clone(),
                    Slot::Writer(Entry {
                        identity: *object,
                        persisted: false,
                    }),
                )
            })
            .collect();

        let cache = Arc::new(Self {
            root,
            index: Mutex::new(Index {
                idle,
                owned,
                damaged: VecDeque::new(),
                total_bytes,
                unpersisted_bytes,
                unpersisted_entries,
            }),
            pressure: Notify::new(),
            released: Notify::new(),
        });
        _ = has_idle.then(|| cache.relieve(available_space(&cache.root), total_bytes));
        let worker = tokio::spawn(Arc::clone(&cache).reclaim(shutdown));
        let unfinished = unfinished
            .into_iter()
            .map(|(_, hash, object, _)| {
                let cache = Arc::clone(&cache);
                (Reservation { cache, hash }, object.size)
            })
            .collect();
        Ok((cache, unfinished, worker))
    }

    pub(crate) fn usage(&self) -> u64 {
        self.index().total_bytes
    }

    pub(crate) fn unpersisted(&self) -> u64 {
        self.index().unpersisted_bytes
    }

    pub(crate) fn capacity(&self, usage: u64) -> u64 {
        CapacityLimits::from_space(available_space(&self.root), usage).capacity
    }

    pub(crate) fn write_limits(&self, reservation: &Reservation) -> WriteLimits {
        let space = available_space(&self.root);
        let (total_bytes, others) = {
            let index = self.index();
            (
                index.total_bytes,
                index
                    .unpersisted_bytes
                    .saturating_sub(index.reserved_bytes(&reservation.hash)),
            )
        };
        let limits = CapacityLimits::from_space(space, total_bytes);
        WriteLimits {
            object: limits.object,
            dirty: limits.dirty_bytes.saturating_sub(others),
        }
    }

    // --- [READS]

    pub(crate) async fn open<T>(
        self: &Arc<Self>,
        hash: &CacheHash,
        acquire: impl FnOnce() -> Result<T, CacheError>,
    ) -> Result<Option<(T, Object)>, CacheError> {
        let indexed = self.index().find(hash);
        match indexed {
            None => Ok(None),
            Some(indexed) => {
                let guard = acquire()?;
                let path = hash.object_path(&self.root);
                let opened = task::spawn_blocking(move || {
                    File::open(path).and_then(|file| Object::read(Arc::new(file)))
                })
                .await?
                .and_then(|object| {
                    (object.identity == indexed)
                        .then_some(object)
                        .ok_or_else(|| io::Error::from(io::ErrorKind::InvalidData))
                });
                match opened {
                    Ok(object) => Ok(Some((guard, object))),
                    Err(error) if is_corrupt_io(&error) => {
                        self.discard(hash, indexed, &error);
                        Ok(None)
                    }
                    Err(error) => Err(CacheError::Disk(error)),
                }
            }
        }
    }

    pub(crate) fn chunks(
        self: &Arc<Self>,
        hash: CacheHash,
        object: Object,
    ) -> impl Stream<Item = io::Result<Bytes>> + use<> {
        let cache = Arc::clone(self);
        let Object {
            file,
            identity,
            head,
        } = object;
        let rest = stream::try_unfold(head.len() as u64, move |offset| {
            let cache = Arc::clone(&cache);
            let hash = hash.clone();
            let file = Arc::clone(&file);
            let read = (offset < identity.size)
                .then(|| task::spawn_blocking(move || read_chunk(&file, offset, identity.size)));
            async move {
                let chunk = OptionFuture::from(read)
                    .await
                    .transpose()?
                    .transpose()
                    .inspect_err(|error| {
                        _ = is_corrupt_io(error).then(|| cache.discard(&hash, identity, error));
                    })?;
                Ok(chunk.map(|chunk| {
                    let next = offset + chunk.len() as u64;
                    (chunk, next)
                }))
            }
        });
        stream::once(future::ready(Ok(head))).chain(rest)
    }

    // --- [WRITES]

    pub(crate) async fn stage(&self) -> Result<File, CacheError> {
        let root = self.root.clone();
        task::spawn_blocking(move || {
            rustix::fs::open(
                &root,
                OFlags::TMPFILE | OFlags::RDWR | OFlags::CLOEXEC,
                Mode::RUSR | Mode::WUSR,
            )
        })
        .await?
        .map(File::from)
        .map_err(|error| CacheError::Disk(error.into()))
    }

    pub(crate) async fn keep(
        self: &Arc<Self>,
        hash: &CacheHash,
        filled: File,
    ) -> Result<Object, CacheError> {
        let object = task::spawn_blocking(move || Object::read(Arc::new(filled))).await??;
        if let Ok(reservation) = self.reserve(hash, None).await
            && let Err(error) = reservation.commit(Arc::clone(&object.file), true).await
        {
            tracing::warn!(%error, "serving a remote artifact without keeping it on disk");
        }
        Ok(object)
    }

    // --- [EVICTION]

    pub(crate) async fn reserve(
        self: &Arc<Self>,
        hash: &CacheHash,
        incoming: Option<u64>,
    ) -> Result<Reservation, CacheError> {
        loop {
            let mut released = pin!(self.released.notified());
            released.as_mut().enable();
            let space = incoming.and_then(|_| available_space(&self.root));
            let claim = self.index().reserve(hash, incoming, space);
            match claim {
                Poll::Pending => released.await,
                Poll::Ready(reserved) => {
                    break reserved.map(|()| Reservation {
                        cache: Arc::clone(self),
                        hash: hash.clone(),
                    });
                }
            }
        }
    }

    async fn reclaim(self: Arc<Self>, mut shutdown: watch::Receiver<Shutdown>) {
        while tokio::select! {
            biased;
            _ = shutdown.wait_for(|state| *state >= Shutdown::Stopping) => false,
            () = self.pressure.notified() => true,
        } {
            self.reclaim_once(true).await;
        }
        self.reclaim_once(false).await;
    }

    async fn reclaim_once(self: &Arc<Self>, evict_capacity: bool) {
        let cache = Arc::clone(self);
        _ = task::spawn_blocking(move || {
            let evict = |hash| {
                Reservation {
                    cache: Arc::clone(&cache),
                    hash,
                }
                .evict()
            };
            iter::from_fn(|| cache.index().damaged.pop_front()).for_each(|hash| {
                _ = evict(hash);
            });
            _ = evict_capacity.then(|| {
                let target = cache.capacity(cache.usage()) / 20 * 17;
                let evicted = iter::from_fn(|| cache.index().withdraw_capacity(target))
                    .map(evict)
                    .take_while(|evicted| *evicted)
                    .count();
                _ = (evicted > 0).then(|| {
                    tracing::info!(
                        evicted,
                        usage = cache.usage(),
                        target,
                        "completed eviction pass"
                    );
                });
            });
        })
        .await;
    }

    fn discard(self: &Arc<Self>, hash: &CacheHash, damaged: Identity, error: &impl Display) {
        _ = self.index().withdraw_damaged(hash, damaged).then(|| {
            tracing::warn!(%hash, %error, "evicting a damaged cache entry");
            self.pressure.notify_one();
        });
    }

    fn relieve(&self, space: Option<(u64, u64)>, usage: u64) {
        _ = (usage > CapacityLimits::from_space(space, usage).capacity / 20 * 19)
            .then(|| self.pressure.notify_one());
    }

    fn index(&self) -> MutexGuard<'_, Index> {
        self.index.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

// --- [OPERATIONS] ----------------------------------------------------------------------

pub(crate) fn effective_memory() -> u64 {
    let info = system::sysinfo();
    let total = u64::from(info.mem_unit).saturating_mul(info.totalram);
    let cgroup = fs::read_to_string("/proc/self/cgroup")
        .ok()
        .and_then(|raw| {
            let rel = raw
                .lines()
                .find_map(|line| line.strip_prefix("0::"))?
                .trim_start_matches('/');
            let mount = Path::new("/sys/fs/cgroup");
            mount
                .join(rel)
                .ancestors()
                .take_while(|dir| dir.starts_with(mount))
                .filter_map(|dir| fs::read_to_string(dir.join("memory.max")).ok())
                .filter_map(|value| value.trim().parse::<u64>().ok())
                .min()
        });
    cgroup.map_or(total, |limit| total.min(limit))
}

fn available_space(root: &Path) -> Option<(u64, u64)> {
    rustix::fs::statvfs(root)
        .ok()
        .map(|disk| (disk.f_bavail.saturating_mul(disk.f_frsize), disk.f_favail))
}

fn read_chunk(file: &File, offset: u64, size: u64) -> io::Result<Bytes> {
    let length = usize::try_from(size - offset).map_or(BUFFER_BYTES, |left| left.min(BUFFER_BYTES));
    let mut chunk = vec![0; length];
    file.read_exact_at(&mut chunk, offset)
        .map(|()| Bytes::from(chunk))
}

fn scan(root: &Path) -> io::Result<Vec<(SystemTime, CacheHash, Identity, bool)>> {
    Ok(fs::read_dir(root)?
        .flatten()
        .flat_map(|shard| fs::read_dir(shard.path()).into_iter().flatten())
        .flatten()
        .filter_map(|entry| {
            let metadata = entry.metadata().ok().filter(Metadata::is_file)?;
            let hash = CacheHash::parse(entry.file_name().to_str()?).ok()?;
            (entry.path() == hash.object_path(root)).then_some((
                metadata.modified().ok()?,
                hash,
                Identity::from(&metadata),
                metadata.permissions().readonly(),
            ))
        })
        .collect())
}
