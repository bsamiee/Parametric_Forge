use std::collections::{HashMap, VecDeque};
use std::fmt::Display;
use std::fs::{self, File, Metadata, Permissions};
use std::io;
use std::iter;
use std::os::unix::fs::{FileExt, MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::task::Poll;
use std::time::{Duration, SystemTime};

use bytes::Bytes;
use futures_util::future::{self, OptionFuture};
use futures_util::stream::{self, Stream, StreamExt, TryStreamExt};
use lru::LruCache;
use rustix::fs::{AtFlags, CWD, Mode, OFlags};
use rustix::process::{self, Resource};
use rustix::system;
use tokio::sync::{Notify, watch};
use tokio::task::{self, JoinHandle};

use crate::error::CacheError;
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
enum Owner {
    FillStaging,
    WriteStaging(u64),
    Writer(Entry),
    Evictor(Option<Entry>),
}

#[derive(Debug, Clone, Copy)]
struct CapacityLimits {
    capacity: u64,
    object: u64,
    dirty_bytes: u64,
    dirty_entries: usize,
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
            .modified()?
            .elapsed()
            .is_ok_and(|age| age >= MTIME_TOUCH_INTERVAL)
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
    retained: HashMap<CacheHash, Identity>,
    owned: HashMap<CacheHash, Owner>,
    damaged: VecDeque<CacheHash>,
    total_bytes: u64,
    unpersisted_bytes: u64,
    unpersisted_entries: usize,
}

impl Index {
    fn find(&mut self, hash: &CacheHash) -> Option<Identity> {
        match self.owned.get(hash) {
            Some(Owner::Writer(entry)) => Some(entry.identity),
            Some(Owner::FillStaging | Owner::WriteStaging(_) | Owner::Evictor(_)) => None,
            None => self
                .idle
                .get(hash)
                .or_else(|| self.retained.get(hash))
                .copied(),
        }
    }

    fn reserve_write(
        &mut self,
        hash: &CacheHash,
        min_size: u64,
        limits: impl FnOnce(u64) -> CapacityLimits,
    ) -> Poll<Result<(), CacheError>> {
        match self.owned.get(hash) {
            Some(Owner::Evictor(_)) => Poll::Pending,
            None if self.idle.contains(hash) || self.retained.contains_key(hash) => {
                Poll::Ready(Err(CacheError::Conflict))
            }
            None => match limits(self.total_bytes) {
                limits if min_size > limits.object => Poll::Ready(Err(CacheError::PayloadTooLarge)),
                limits
                    if self.unpersisted_entries >= limits.dirty_entries
                        || self.unpersisted_bytes.saturating_add(min_size) > limits.dirty_bytes =>
                {
                    Poll::Ready(Err(CacheError::Overloaded))
                }
                _ => {
                    self.owned
                        .insert(hash.clone(), Owner::WriteStaging(min_size));
                    self.unpersisted_entries += 1;
                    self.unpersisted_bytes += min_size;
                    Poll::Ready(Ok(()))
                }
            },
            Some(Owner::FillStaging | Owner::WriteStaging(_) | Owner::Writer(_)) => {
                Poll::Ready(Err(CacheError::Conflict))
            }
        }
    }

    fn reserve_persisted(&mut self, hash: &CacheHash) -> Poll<Result<(), CacheError>> {
        match self.owned.get(hash) {
            Some(Owner::Evictor(_)) => Poll::Pending,
            None if !self.idle.contains(hash) && !self.retained.contains_key(hash) => {
                self.owned.insert(hash.clone(), Owner::FillStaging);
                Poll::Ready(Ok(()))
            }
            _ => Poll::Ready(Err(CacheError::Conflict)),
        }
    }

    fn reserved_bytes(&self, hash: &CacheHash) -> u64 {
        match self.owned.get(hash) {
            Some(Owner::WriteStaging(reserved)) => *reserved,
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
            Some(Owner::WriteStaging(reserved)) => {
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

    fn commit(&mut self, hash: &CacheHash, entry: Entry) {
        if let Some(owner) = self.owned.get_mut(hash) {
            if let Owner::WriteStaging(reserved) = *owner {
                self.unpersisted_bytes = self.unpersisted_bytes - reserved + entry.identity.size;
            }
            *owner = Owner::Writer(entry);
            self.total_bytes += entry.identity.size;
        }
    }

    fn mark_persisted(&mut self, hash: &CacheHash) {
        if let Some(Owner::Writer(entry)) = self.owned.get_mut(hash)
            && !entry.persisted
        {
            entry.persisted = true;
            self.unpersisted_bytes -= entry.identity.size;
            self.unpersisted_entries -= 1;
        }
    }

    fn settle_removed(&mut self, hash: &CacheHash) {
        if let Some(owner) = self.owned.get_mut(hash) {
            let removed = match *owner {
                Owner::Writer(entry) => {
                    *owner = Owner::Evictor(None);
                    Some(entry)
                }
                Owner::Evictor(entry) => {
                    *owner = Owner::Evictor(None);
                    entry
                }
                Owner::FillStaging | Owner::WriteStaging(_) => None,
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

    fn release(&mut self, hash: &CacheHash) -> Option<Owner> {
        let owner = self.owned.remove(hash)?;
        match owner {
            Owner::WriteStaging(reserved) => {
                self.unpersisted_bytes -= reserved;
                self.unpersisted_entries -= 1;
            }
            Owner::FillStaging | Owner::Evictor(None) => {}
            Owner::Writer(entry) | Owner::Evictor(Some(entry)) => {
                if entry.persisted {
                    self.idle.put(hash.clone(), entry.identity);
                } else {
                    self.retained.insert(hash.clone(), entry.identity);
                }
            }
        }
        Some(owner)
    }

    fn withdraw_capacity(&mut self, target: u64) -> Option<CacheHash> {
        (self.total_bytes > target)
            .then(|| self.idle.pop_lru())
            .flatten()
            .map(|(hash, identity)| {
                self.owned.insert(
                    hash.clone(),
                    Owner::Evictor(Some(Entry {
                        identity,
                        persisted: true,
                    })),
                );
                hash
            })
    }

    fn withdraw_damaged(&mut self, hash: &CacheHash, damaged: Identity) -> bool {
        let entry = match (self.idle.peek(hash), self.retained.get(hash)) {
            (Some(found), _) if *found == damaged => {
                self.idle.pop_entry(hash).map(|(_, identity)| Entry {
                    identity,
                    persisted: true,
                })
            }
            (_, Some(found)) if *found == damaged => {
                self.retained.remove(hash).map(|identity| Entry {
                    identity,
                    persisted: false,
                })
            }
            _ => None,
        };
        entry.is_some_and(|entry| {
            self.owned.insert(hash.clone(), Owner::Evictor(Some(entry)));
            self.damaged.push_back(hash.clone());
            true
        })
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

    pub(crate) async fn intact(&self, expected_size: u64) -> bool {
        let path = self.path();
        task::spawn_blocking(move || {
            fs::metadata(path).is_ok_and(|meta| meta.is_file() && meta.len() == expected_size)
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
            if !persisted {
                let mut index = self.cache.index();
                let limits = self.cache.limits(index.total_bytes);
                index.claim_unpersisted(&self.hash, object.size, limits.dirty_bytes)?;
            }
            rustix::fs::linkat(&*file, "", CWD, &path, AtFlags::EMPTY_PATH)
                .map_err(io::Error::from)?;
            let mut index = self.cache.index();
            index.commit(
                &self.hash,
                Entry {
                    identity: object,
                    persisted,
                },
            );
            self.cache.relieve(&index);
            drop(index);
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
        let mut index = self.cache.index();
        if let Some(Owner::Writer(_)) = index.release(&self.hash) {
            self.cache.relieve(&index);
        }
        drop(index);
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
        let info = system::sysinfo();
        let total_ram = u64::from(info.mem_unit).saturating_mul(info.totalram);
        let per_body = (BUFFER_BYTES as u64).saturating_mul(2);
        let mem_budget = usize::try_from(total_ram / 8 / per_body).unwrap_or(usize::MAX);
        fd_budget.min(mem_budget).max(16)
    }

    pub(crate) async fn load(
        root: PathBuf,
        shutdown: watch::Receiver<bool>,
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
        let mut idle = LruCache::unbounded();
        for (_, hash, object, _) in persisted {
            idle.put(hash, object);
        }
        let owned = unfinished
            .iter()
            .map(|(_, hash, object, _)| {
                (
                    hash.clone(),
                    Owner::Writer(Entry {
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
                retained: HashMap::new(),
                owned,
                damaged: VecDeque::new(),
                total_bytes,
                unpersisted_bytes,
                unpersisted_entries,
            }),
            pressure: Notify::new(),
            released: Notify::new(),
        });
        cache.relieve(&cache.index());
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
        self.limits(usage).capacity
    }

    pub(crate) fn write_limits(&self, reservation: &Reservation) -> WriteLimits {
        let (total_bytes, others) = {
            let index = self.index();
            (
                index.total_bytes,
                index
                    .unpersisted_bytes
                    .saturating_sub(index.reserved_bytes(&reservation.hash)),
            )
        };
        let limits = self.limits(total_bytes);
        WriteLimits {
            object: limits.object,
            dirty: limits.dirty_bytes.saturating_sub(others),
        }
    }

    // --- [READS]

    pub(crate) async fn open(self: &Arc<Self>, hash: &CacheHash) -> Option<Object> {
        let indexed = self.index().find(hash)?;
        let path = hash.object_path(&self.root);
        let opened = task::spawn_blocking(move || {
            File::open(path).and_then(|file| Object::read(Arc::new(file)))
        })
        .await
        .map_err(io::Error::from)
        .flatten()
        .and_then(|object| {
            (object.identity == indexed)
                .then_some(object)
                .ok_or_else(|| io::Error::from(io::ErrorKind::InvalidData))
        });
        opened
            .inspect_err(|error| self.discard(hash, indexed, error))
            .ok()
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
            let file = Arc::clone(&file);
            let read = (offset < identity.size)
                .then(|| task::spawn_blocking(move || read_chunk(&file, offset, identity.size)));
            async move {
                let chunk = OptionFuture::from(read).await.transpose()?.transpose()?;
                Ok(chunk.map(|chunk| {
                    let next = offset + chunk.len() as u64;
                    (chunk, next)
                }))
            }
        });
        stream::once(future::ready(Ok(head)))
            .chain(rest)
            .inspect_err(move |error| cache.discard(&hash, identity, error))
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

    pub(crate) async fn reserve_write(
        self: &Arc<Self>,
        hash: &CacheHash,
        min_size: u64,
    ) -> Result<Reservation, CacheError> {
        self.reserve(hash, |index| {
            index.reserve_write(hash, min_size, |usage| self.limits(usage))
        })
        .await
    }

    pub(crate) async fn keep(
        self: &Arc<Self>,
        hash: &CacheHash,
        filled: File,
    ) -> Result<Object, CacheError> {
        let object = task::spawn_blocking(move || Object::read(Arc::new(filled))).await??;
        if let Ok(reservation) = self
            .reserve(hash, |index| index.reserve_persisted(hash))
            .await
            && let Err(error) = reservation.commit(Arc::clone(&object.file), true).await
        {
            tracing::warn!(%error, "serving a remote artifact without keeping it on disk");
        }
        Ok(object)
    }

    // --- [EVICTION]

    async fn reserve(
        self: &Arc<Self>,
        hash: &CacheHash,
        mut attempt: impl FnMut(&mut Index) -> Poll<Result<(), CacheError>>,
    ) -> Result<Reservation, CacheError> {
        loop {
            let released = self.released.notified();
            let reserved = attempt(&mut self.index());
            match reserved {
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

    async fn reclaim(self: Arc<Self>, mut shutdown: watch::Receiver<bool>) {
        while tokio::select! {
            biased;
            _ = shutdown.wait_for(|stopped| *stopped) => false,
            () = self.pressure.notified() => true,
        } {
            self.reclaim_once(true).await;
        }
        self.reclaim_once(false).await;
    }

    async fn reclaim_once(self: &Arc<Self>, evict_capacity: bool) {
        let cache = Arc::clone(self);
        _ = task::spawn_blocking(move || {
            iter::from_fn(|| cache.index().damaged.pop_front())
                .map(|hash| Reservation {
                    cache: Arc::clone(&cache),
                    hash,
                })
                .for_each(|reservation| {
                    _ = reservation.evict();
                });
            _ = evict_capacity.then(|| {
                let target = cache.capacity(cache.usage()) / 20 * 17;
                let evicted = iter::from_fn(|| cache.index().withdraw_capacity(target))
                    .map(|hash| Reservation {
                        cache: Arc::clone(&cache),
                        hash,
                    })
                    .map(Reservation::evict)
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

    fn limits(&self, usage: u64) -> CapacityLimits {
        rustix::fs::statvfs(&self.root).map_or(
            CapacityLimits {
                capacity: u64::MAX,
                object: u64::MAX / 20,
                dirty_bytes: u64::MAX / 20 * 16,
                dirty_entries: MAX_PENDING_UPLOADS,
            },
            |disk| {
                let capacity = usage.midpoint(disk.f_bavail.saturating_mul(disk.f_frsize));
                CapacityLimits {
                    capacity,
                    object: capacity / 20,
                    dirty_bytes: capacity / 20 * 16,
                    dirty_entries: usize::try_from(disk.f_favail / 2)
                        .map_or(MAX_PENDING_UPLOADS, |inodes| {
                            inodes.min(MAX_PENDING_UPLOADS)
                        })
                        .max(1),
                }
            },
        )
    }

    fn relieve(&self, index: &Index) {
        _ = (!index.idle.is_empty()
            && index.total_bytes > self.capacity(index.total_bytes) / 20 * 19)
            .then(|| self.pressure.notify_one());
    }

    fn index(&self) -> MutexGuard<'_, Index> {
        self.index.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

// --- [OPERATIONS] ----------------------------------------------------------------------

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
