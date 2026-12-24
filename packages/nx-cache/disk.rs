use std::collections::HashMap;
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
use futures_util::future;
use futures_util::stream::{self, Stream, StreamExt, TryStreamExt};
use lru::LruCache;
use rustix::fs::{AtFlags, CWD, Mode, OFlags};
use sha2::{Digest, Sha256};
use tokio::sync::Notify;
use tokio::task;

use crate::error::CacheError;
use crate::hash::CacheHash;
use crate::telemetry::CacheTier;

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

#[derive(Debug, Clone, Copy)]
struct Entry {
    identity: Identity,
    persisted: bool,
}

#[derive(Debug, Clone, Copy)]
enum Slot {
    Staging(Option<u64>),
    Writer(Entry),
    Unpersisted(Identity),
    Evictor(Option<Entry>),
}

impl Slot {
    const fn unpersisted(self) -> Option<u64> {
        match self {
            Self::Staging(reserved) => reserved,
            Self::Unpersisted(identity)
            | Self::Writer(Entry {
                identity,
                persisted: false,
            }) => Some(identity.size),
            Self::Writer(_) | Self::Evictor(_) => None,
        }
    }
}

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone)]
pub(crate) struct Object {
    tier: CacheTier,
    file: Arc<File>,
    identity: Identity,
    head: Bytes,
}

impl Object {
    fn read(file: File, tier: CacheTier) -> io::Result<Self> {
        let metadata = file.metadata()?;
        let identity = Identity::from(&metadata);
        let head = read_chunk(&file, 0, identity.size)?;
        _ = metadata
            .modified()?
            .elapsed()
            .is_ok_and(|age| age >= MTIME_TOUCH_INTERVAL)
            .then(|| file.set_modified(SystemTime::now()));
        Ok(Self {
            tier,
            file: Arc::new(file),
            identity,
            head,
        })
    }

    pub(crate) const fn tier(&self) -> CacheTier {
        self.tier
    }

    pub(crate) const fn size(&self) -> u64 {
        self.identity.size
    }
}

#[derive(Debug)]
struct Index {
    idle: LruCache<CacheHash, Identity>,
    owned: HashMap<CacheHash, Slot>,
    total_bytes: u64,
}

impl Index {
    fn find(&mut self, hash: &CacheHash) -> Option<Identity> {
        match self.owned.get(hash) {
            Some(Slot::Writer(Entry { identity, .. }) | Slot::Unpersisted(identity)) => {
                Some(*identity)
            }
            Some(Slot::Staging(_) | Slot::Evictor(_)) => None,
            None => self.idle.get(hash).copied(),
        }
    }

    fn reserve(&mut self, hash: &CacheHash) -> Poll<Result<(), CacheError>> {
        match self.owned.get(hash) {
            Some(Slot::Evictor(_)) => Poll::Pending,
            None if !self.idle.contains(hash) => {
                self.owned.insert(hash.clone(), Slot::Staging(None));
                Poll::Ready(Ok(()))
            }
            _ => Poll::Ready(Err(CacheError::Conflict)),
        }
    }

    fn claim(&mut self, hash: &CacheHash, size: u64, capacity: u64) -> Result<(), CacheError> {
        let pending = self
            .owned
            .iter()
            .filter(|(owner, _)| *owner != hash)
            .filter_map(|(_, slot)| slot.unpersisted());
        let (entries, bytes) = pending.fold((1, size), |(entries, bytes), held| {
            (entries + 1, bytes.saturating_add(held))
        });
        match capacity / 20 {
            object if size > object => Err(CacheError::PayloadTooLarge),
            object if entries > MAX_PENDING_UPLOADS || bytes > object * 16 => {
                Err(CacheError::Overloaded)
            }
            _ => {
                self.owned.insert(hash.clone(), Slot::Staging(Some(size)));
                Ok(())
            }
        }
    }

    fn release(&mut self, hash: &CacheHash) {
        match self.owned.remove(hash) {
            Some(Slot::Writer(entry) | Slot::Evictor(Some(entry))) if entry.persisted => {
                self.idle.put(hash.clone(), entry.identity);
            }
            Some(
                Slot::Writer(Entry { identity, .. })
                | Slot::Evictor(Some(Entry { identity, .. }))
                | Slot::Unpersisted(identity),
            ) => {
                self.owned.insert(hash.clone(), Slot::Unpersisted(identity));
            }
            Some(Slot::Staging(_) | Slot::Evictor(None)) | None => {}
        }
    }

    fn withdraw_oldest(&mut self, target: u64) -> Option<CacheHash> {
        (self.total_bytes > target)
            .then(|| {
                self.idle
                    .peek_lru()
                    .map(|(hash, entry)| (hash.clone(), *entry))
            })
            .flatten()
            .filter(|(hash, identity)| self.withdraw(hash, *identity))
            .map(|(hash, _)| hash)
    }

    fn withdraw(&mut self, hash: &CacheHash, identity: Identity) -> bool {
        let persisted = self.idle.peek(hash) == Some(&identity);
        let withdrawn = persisted
            || matches!(self.owned.get(hash), Some(Slot::Unpersisted(held)) if *held == identity);
        _ = withdrawn.then(|| {
            self.idle.pop(hash);
            self.owned.insert(
                hash.clone(),
                Slot::Evictor(Some(Entry {
                    identity,
                    persisted,
                })),
            )
        });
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

    pub(crate) fn claim(&self, size: u64) -> Result<(), CacheError> {
        let capacity = self.cache.capacity()?;
        self.cache.index().claim(&self.hash, size, capacity)
    }

    pub(crate) async fn commit(self, file: Arc<File>, persisted: bool) -> Result<Self, CacheError> {
        task::spawn_blocking(move || {
            let path = self.path();
            persisted
                .then(|| file.set_permissions(Permissions::from_mode(PERSISTED_MODE)))
                .transpose()?;
            file.sync_all()?;
            let identity = Identity::from(&file.metadata()?);
            path.parent().map_or(Ok(()), fs::create_dir_all)?;
            rustix::fs::linkat(&*file, "", CWD, &path, AtFlags::EMPTY_PATH)
                .map_err(io::Error::from)?;
            let mut index = self.cache.index();
            index.total_bytes += identity.size;
            index.owned.insert(
                self.hash.clone(),
                Slot::Writer(Entry {
                    identity,
                    persisted,
                }),
            );
            drop(index);
            self.cache.pressure.notify_one();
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
        if let Some(Slot::Writer(entry)) = self.cache.index().owned.get_mut(&self.hash) {
            entry.persisted = true;
        }
        Ok(())
    }

    pub(crate) async fn is_damaged(&self, size: u64) -> bool {
        let path = self.path();
        task::spawn_blocking(move || match fs::metadata(path) {
            Ok(metadata) => metadata.len() != size,
            Err(error) => error.kind() == io::ErrorKind::NotFound,
        })
        .await
        .unwrap_or(false)
    }

    pub(crate) async fn discard(self) {
        _ = task::spawn_blocking(move || self.evict()).await;
    }

    fn evict(self) -> bool {
        match fs::remove_file(self.path()) {
            Err(error) if error.kind() != io::ErrorKind::NotFound => {
                tracing::warn!(hash = %self.hash, %error, "failed to unlink evicted cache entry");
                false
            }
            _ => {
                let mut index = self.cache.index();
                let evicted = index.owned.insert(self.hash.clone(), Slot::Evictor(None));
                index.total_bytes -= match evicted {
                    Some(Slot::Writer(entry) | Slot::Evictor(Some(entry))) => entry.identity.size,
                    _ => 0,
                };
                true
            }
        }
    }
}

impl Drop for Reservation {
    fn drop(&mut self) {
        self.cache.index().release(&self.hash);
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
    pub(crate) async fn load(
        root: PathBuf,
    ) -> Result<(Arc<Self>, Vec<(Reservation, u64)>), CacheError> {
        let (root, objects) = task::spawn_blocking(move || {
            fs::create_dir_all(&root)?;
            let mut objects = scan(&root)?;
            objects.sort_unstable_by_key(|(modified, ..)| *modified);
            Ok::<_, io::Error>((root, objects))
        })
        .await??;

        let total_bytes = objects.iter().map(|(.., entry)| entry.identity.size).sum();
        let (persisted, unfinished): (Vec<_>, Vec<_>) =
            objects.into_iter().partition(|(.., entry)| entry.persisted);
        tracing::info!(
            root = %root.display(),
            entries = persisted.len() + unfinished.len(),
            unfinished = unfinished.len(),
            total_bytes,
            "loaded local cache index"
        );
        let mut idle = LruCache::unbounded();
        for (_, hash, entry) in persisted {
            idle.put(hash, entry.identity);
        }
        let owned = unfinished
            .iter()
            .map(|(_, hash, entry)| (hash.clone(), Slot::Writer(*entry)))
            .collect();
        let cache = Arc::new(Self {
            root,
            index: Mutex::new(Index {
                idle,
                owned,
                total_bytes,
            }),
            pressure: Notify::new(),
            released: Notify::new(),
        });
        cache.pressure.notify_one();
        let unfinished = unfinished
            .into_iter()
            .map(|(_, hash, entry)| (cache.own(hash), entry.identity.size))
            .collect();
        Ok((cache, unfinished))
    }

    pub(crate) fn usage(&self) -> u64 {
        self.index().total_bytes
    }

    pub(crate) fn unpersisted(&self) -> u64 {
        let index = self.index();
        index
            .owned
            .values()
            .filter_map(|slot| slot.unpersisted())
            .sum()
    }

    pub(crate) fn capacity(&self) -> io::Result<u64> {
        let disk = rustix::fs::statvfs(&self.root)?;
        Ok(self
            .usage()
            .midpoint(disk.f_bavail.saturating_mul(disk.f_frsize)))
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
            Some(identity) => {
                let guard = acquire()?;
                let path = hash.object_path(&self.root);
                let opened = task::spawn_blocking(move || {
                    let object = Object::read(File::open(path)?, CacheTier::Disk)?;
                    (object.identity == identity)
                        .then_some(object)
                        .ok_or_else(|| io::ErrorKind::InvalidData.into())
                })
                .await?;
                match opened {
                    Ok(object) => Ok(Some((guard, object))),
                    Err(error) if self.discard(hash, identity, &error) => Ok(None),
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
            ..
        } = object;
        let rest = stream::iter((0..identity.size).step_by(BUFFER_BYTES).skip(1))
            .then(move |offset| {
                let file = Arc::clone(&file);
                async move {
                    task::spawn_blocking(move || read_chunk(&file, offset, identity.size)).await?
                }
            })
            .inspect_err(move |error| {
                cache.discard(&hash, identity, error);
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
        let object = task::spawn_blocking(move || Object::read(filled, CacheTier::R2)).await??;
        if let Ok(reservation) = self.reserve(hash).await
            && let Err(error) = reservation.commit(Arc::clone(&object.file), true).await
        {
            tracing::warn!(%error, "serving a remote artifact without keeping it on disk");
        }
        Ok(object)
    }

    pub(crate) async fn reserve(
        self: &Arc<Self>,
        hash: &CacheHash,
    ) -> Result<Reservation, CacheError> {
        loop {
            let mut released = pin!(self.released.notified());
            released.as_mut().enable();
            let reserved = self.index().reserve(hash);
            match reserved {
                Poll::Pending => released.await,
                Poll::Ready(reserved) => break reserved.map(|()| self.own(hash.clone())),
            }
        }
    }

    // --- [EVICTION]

    pub(crate) async fn reclaim(self: Arc<Self>) {
        loop {
            self.pressure.notified().await;
            let cache = Arc::clone(&self);
            _ = task::spawn_blocking(move || cache.relieve()).await;
        }
    }

    fn relieve(self: &Arc<Self>) {
        let share = self.capacity().map_or(u64::MAX / 20, |bytes| bytes / 20);
        _ = (self.usage() > share * 19).then(|| {
            let evicted = iter::from_fn(|| self.index().withdraw_oldest(share * 17))
                .map(|hash| self.own(hash).evict())
                .take_while(|evicted| *evicted)
                .count();
            tracing::info!(evicted, usage = self.usage(), "completed eviction pass");
        });
    }

    fn discard(self: &Arc<Self>, hash: &CacheHash, damaged: Identity, error: &io::Error) -> bool {
        let is_damage = matches!(
            error.kind(),
            io::ErrorKind::NotFound | io::ErrorKind::InvalidData | io::ErrorKind::UnexpectedEof
        );
        _ = (is_damage && self.index().withdraw(hash, damaged)).then(|| {
            tracing::warn!(%hash, %error, "evicting a damaged cache entry");
            let entry = self.own(hash.clone());
            task::spawn_blocking(move || entry.evict())
        });
        is_damage
    }

    fn own(self: &Arc<Self>, hash: CacheHash) -> Reservation {
        Reservation {
            cache: Arc::clone(self),
            hash,
        }
    }

    fn index(&self) -> MutexGuard<'_, Index> {
        self.index.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

// --- [OPERATIONS] ----------------------------------------------------------------------

pub(crate) async fn digest(path: PathBuf, size: u64) -> Result<String, CacheError> {
    let digest = task::spawn_blocking(move || {
        let file = File::open(path)?;
        (0..size)
            .step_by(BUFFER_BYTES)
            .try_fold(Sha256::new(), |hasher, offset| {
                read_chunk(&file, offset, size).map(|chunk| hasher.chain_update(chunk))
            })
    })
    .await??;
    Ok(hex::encode(digest.finalize()))
}

fn read_chunk(file: &File, offset: u64, size: u64) -> io::Result<Bytes> {
    let length = usize::try_from(size - offset).map_or(BUFFER_BYTES, |left| left.min(BUFFER_BYTES));
    let mut chunk = vec![0; length];
    file.read_exact_at(&mut chunk, offset)
        .map(|()| Bytes::from(chunk))
}

fn scan(root: &Path) -> io::Result<Vec<(SystemTime, CacheHash, Entry)>> {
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
                Entry {
                    identity: Identity::from(&metadata),
                    persisted: metadata.permissions().readonly(),
                },
            ))
        })
        .collect())
}
