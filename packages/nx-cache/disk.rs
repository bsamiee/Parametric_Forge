use std::collections::HashMap;
use std::fmt::Display;
use std::fs::{self, File, Metadata, Permissions};
use std::io;
use std::iter;
use std::mem;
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
use tokio::sync::Notify;
use tokio::task;

use crate::error::CacheError;
use crate::hash::CacheHash;
use crate::telemetry::{EvictionReason, Telemetry};

// --- [CONSTANTS] -----------------------------------------------------------------------

const MTIME_TOUCH_INTERVAL: Duration = Duration::from_hours(1);
const PERSISTED_MODE: u32 = 0o400;

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy)]
pub(crate) struct DiskStats {
    pub(crate) total_bytes: u64,
    pub(crate) max_bytes: u64,
    pub(crate) entries: usize,
}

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
enum Owner {
    Writer(Option<Identity>),
    Evictor(Option<Identity>),
}

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone)]
pub(crate) struct Object {
    file: Arc<File>,
    identity: Identity,
    head: Bytes,
}

impl Object {
    fn read(file: Arc<File>, buffer_bytes: usize) -> io::Result<Self> {
        let metadata = file.metadata()?;
        let identity = Identity::from(&metadata);
        let head = read_chunk(&file, 0, identity.size, buffer_bytes)?;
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
    owned: HashMap<CacheHash, Owner>,
    total_bytes: u64,
}

impl Index {
    fn find(&mut self, hash: &CacheHash) -> Option<Identity> {
        match self.owned.get(hash) {
            Some(Owner::Writer(object)) => *object,
            Some(Owner::Evictor(_)) => None,
            None => self.idle.get(hash).copied(),
        }
    }

    fn reserve(&mut self, hash: &CacheHash) -> Poll<Result<(), CacheError>> {
        match self.owned.get(hash) {
            Some(Owner::Evictor(_)) => Poll::Pending,
            None if !self.idle.contains(hash) => {
                self.owned.insert(hash.clone(), Owner::Writer(None));
                Poll::Ready(Ok(()))
            }
            _ => Poll::Ready(Err(CacheError::Conflict)),
        }
    }

    fn settle(&mut self, hash: &CacheHash, object: Option<Identity>) {
        if let Some(Owner::Writer(held) | Owner::Evictor(held)) = self.owned.get_mut(hash) {
            let replaced = mem::replace(held, object).map_or(0, |held| held.size);
            self.total_bytes = self.total_bytes - replaced + object.map_or(0, |object| object.size);
        }
    }

    fn release(&mut self, hash: &CacheHash) -> Option<Owner> {
        let owner = self.owned.remove(hash)?;
        if let Owner::Writer(Some(object)) | Owner::Evictor(Some(object)) = owner {
            self.idle.put(hash.clone(), object);
        }
        Some(owner)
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

    pub(crate) async fn commit(self, file: Arc<File>, persisted: bool) -> Result<Self, CacheError> {
        task::spawn_blocking(move || {
            let path = self.path();
            persisted
                .then(|| file.set_permissions(Permissions::from_mode(PERSISTED_MODE)))
                .transpose()?;
            file.sync_all()?;
            path.parent().map_or(Ok(()), fs::create_dir_all)?;
            let object = Identity::from(&file.metadata()?);
            rustix::fs::linkat(&*file, "", CWD, &path, AtFlags::EMPTY_PATH)
                .map_err(io::Error::from)?;
            let mut index = self.cache.index();
            index.settle(&self.hash, Some(object));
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
        .await?
        .map_err(CacheError::Disk)
    }

    fn evict(self, reason: EvictionReason) -> bool {
        match fs::remove_file(self.path()) {
            Err(error) if error.kind() != io::ErrorKind::NotFound => {
                tracing::warn!(hash = %self.hash, %error, "failed to unlink evicted cache entry");
                false
            }
            _ => {
                self.cache.index().settle(&self.hash, None);
                self.cache.telemetry.evicted(reason);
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
    max_bytes: u64,
    buffer_bytes: usize,
    index: Mutex<Index>,
    pressure: Notify,
    released: Notify,
    telemetry: Arc<Telemetry>,
}

impl DiskCache {
    pub(crate) async fn load(
        root: PathBuf,
        max_bytes: u64,
        buffer_bytes: usize,
        telemetry: Arc<Telemetry>,
    ) -> Result<(Arc<Self>, Vec<(Reservation, u64)>), CacheError> {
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
        tracing::info!(
            root = %root.display(),
            entries = persisted.len() + unfinished.len(),
            unfinished = unfinished.len(),
            total_bytes,
            "loaded local cache index"
        );
        let mut idle = LruCache::unbounded();
        for (_, hash, object, _) in persisted {
            idle.put(hash, object);
        }
        let owned = unfinished
            .iter()
            .map(|(_, hash, object, _)| (hash.clone(), Owner::Writer(Some(*object))))
            .collect();

        let cache = Arc::new(Self {
            root,
            max_bytes,
            buffer_bytes,
            index: Mutex::new(Index {
                idle,
                owned,
                total_bytes,
            }),
            pressure: Notify::new(),
            released: Notify::new(),
            telemetry,
        });
        cache.relieve(&cache.index());
        tokio::spawn(Arc::clone(&cache).reclaim());
        let unfinished = unfinished
            .into_iter()
            .map(|(_, hash, object, _)| {
                let cache = Arc::clone(&cache);
                (Reservation { cache, hash }, object.size)
            })
            .collect();
        Ok((cache, unfinished))
    }

    pub(crate) fn stats(&self) -> DiskStats {
        let index = self.index();
        let held = index
            .owned
            .values()
            .filter(|owner| matches!(owner, Owner::Writer(Some(_)) | Owner::Evictor(Some(_))));
        DiskStats {
            total_bytes: index.total_bytes,
            max_bytes: self.max_bytes,
            entries: index.idle.len() + held.count(),
        }
    }

    pub(crate) const fn buffer_bytes(&self) -> usize {
        self.buffer_bytes
    }

    // --- [READS]

    pub(crate) async fn open(self: &Arc<Self>, hash: &CacheHash) -> Option<Object> {
        let indexed = self.index().find(hash)?;
        let path = hash.object_path(&self.root);
        let buffer_bytes = self.buffer_bytes;
        let opened = task::spawn_blocking(move || {
            File::open(path).and_then(|file| Object::read(Arc::new(file), buffer_bytes))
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
        let buffer_bytes = self.buffer_bytes;
        let Object {
            file,
            identity,
            head,
        } = object;
        let rest = stream::try_unfold(head.len() as u64, move |offset| {
            let file = Arc::clone(&file);
            let read = (offset < identity.size).then(|| {
                task::spawn_blocking(move || read_chunk(&file, offset, identity.size, buffer_bytes))
            });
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

    pub(crate) async fn reserve(
        self: &Arc<Self>,
        hash: &CacheHash,
    ) -> Result<Reservation, CacheError> {
        loop {
            let released = self.released.notified();
            let reserved = self.index().reserve(hash);
            match reserved {
                Poll::Pending => released.await,
                Poll::Ready(reserved) => {
                    return reserved.map(|()| Reservation {
                        cache: Arc::clone(self),
                        hash: hash.clone(),
                    });
                }
            }
        }
    }

    pub(crate) async fn keep(
        self: &Arc<Self>,
        hash: &CacheHash,
        filled: File,
    ) -> Result<Object, CacheError> {
        let buffer_bytes = self.buffer_bytes;
        let object =
            task::spawn_blocking(move || Object::read(Arc::new(filled), buffer_bytes)).await??;
        if let Ok(reservation) = self.reserve(hash).await
            && let Err(error) = reservation.commit(Arc::clone(&object.file), true).await
        {
            tracing::warn!(%error, "serving a remote artifact without keeping it on disk");
        }
        Ok(object)
    }

    // --- [EVICTION]

    async fn reclaim(self: Arc<Self>) {
        loop {
            self.pressure.notified().await;
            let cache = Arc::clone(&self);
            _ = task::spawn_blocking(move || {
                let target = cache.max_bytes / 20 * 17;
                let evicted = iter::from_fn(|| {
                    cache.withdraw(|index| {
                        (index.total_bytes > target)
                            .then(|| index.idle.pop_lru())
                            .flatten()
                    })
                })
                .map(|reservation| reservation.evict(EvictionReason::Capacity))
                .take_while(|evicted| *evicted)
                .count();
                let DiskStats {
                    total_bytes,
                    entries,
                    ..
                } = cache.stats();
                tracing::info!(evicted, total_bytes, entries, "completed eviction pass");
            })
            .await;
        }
    }

    fn discard(self: &Arc<Self>, hash: &CacheHash, damaged: Identity, error: &impl Display) {
        let withdrawn = self.withdraw(|index| {
            (index.idle.peek(hash) == Some(&damaged))
                .then(|| index.idle.pop_entry(hash))
                .flatten()
        });
        if let Some(reservation) = withdrawn {
            tracing::warn!(%hash, %error, "evicting a damaged cache entry");
            task::spawn_blocking(move || reservation.evict(EvictionReason::Corrupt));
        }
    }

    fn withdraw(
        self: &Arc<Self>,
        pick: impl FnOnce(&mut Index) -> Option<(CacheHash, Identity)>,
    ) -> Option<Reservation> {
        let mut index = self.index();
        let (hash, object) = pick(&mut index)?;
        index
            .owned
            .insert(hash.clone(), Owner::Evictor(Some(object)));
        drop(index);
        Some(Reservation {
            cache: Arc::clone(self),
            hash,
        })
    }

    fn relieve(&self, index: &Index) {
        if index.total_bytes > self.max_bytes / 20 * 19 {
            self.pressure.notify_one();
        }
    }

    fn index(&self) -> MutexGuard<'_, Index> {
        self.index.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

// --- [OPERATIONS] ----------------------------------------------------------------------

fn read_chunk(file: &File, offset: u64, size: u64, buffer_bytes: usize) -> io::Result<Bytes> {
    let length = usize::try_from(size - offset).map_or(buffer_bytes, |left| left.min(buffer_bytes));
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
            Some((
                metadata.modified().ok()?,
                hash,
                Identity::from(&metadata),
                metadata.permissions().readonly(),
            ))
        })
        .collect())
}
