use std::collections::{BTreeSet, HashMap, HashSet};
use std::io;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, UNIX_EPOCH};

use futures_util::stream::{self, StreamExt};
use tokio::fs::{self, File};
use tokio::io::AsyncWriteExt;
use tokio::sync::{Notify, watch};

use crate::error::CacheError;
use crate::hash::CacheHash;

// --- [CONSTANTS] -----------------------------------------------------------------------

const TMP_DIR_NAME: &str = ".tmp";
const HEALTH_PROBE_PREFIX: &str = ".healthcheck.";
const EVICT_DELETE_CONCURRENCY: usize = 8;

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone, Copy)]
pub(crate) struct DiskStats {
    pub(crate) total_bytes: u64,
    pub(crate) entries: usize,
}

#[derive(Debug)]
pub(crate) enum LocalRead {
    Hit { file: File, size: u64 },
    Miss,
    Corrupt,
}

#[derive(Debug, Clone, Copy)]
struct Entry {
    size: u64,
    seq: u64,
    pins: usize,
}

#[derive(Debug, Default)]
struct LruIndex {
    entries: HashMap<CacheHash, Entry>,
    order: BTreeSet<(u64, CacheHash)>,
    in_flight: HashSet<CacheHash>,
    total_bytes: u64,
    next_seq: u64,
}

impl LruIndex {
    const fn bump_seq(&mut self) -> u64 {
        let seq = self.next_seq;
        self.next_seq = self.next_seq.saturating_add(1);
        seq
    }

    fn insert(&mut self, hash: CacheHash, size: u64, pinned: bool) {
        let seq = self.bump_seq();
        let added_pins = usize::from(pinned);
        let prev_pins = self.entries.remove(&hash).map_or(0, |old| {
            self.order.remove(&(old.seq, hash.clone()));
            self.total_bytes = self.total_bytes.saturating_sub(old.size);
            old.pins
        });
        self.total_bytes = self.total_bytes.saturating_add(size);
        self.order.insert((seq, hash.clone()));
        self.entries.insert(
            hash,
            Entry {
                size,
                seq,
                pins: prev_pins.saturating_add(added_pins),
            },
        );
    }

    fn touch(&mut self, hash: &CacheHash, size: u64) {
        match self.entries.get(hash).copied() {
            Some(old) => {
                let seq = self.bump_seq();
                self.order.remove(&(old.seq, hash.clone()));
                self.total_bytes = self
                    .total_bytes
                    .saturating_sub(old.size)
                    .saturating_add(size);
                self.order.insert((seq, hash.clone()));
                self.entries.insert(
                    hash.clone(),
                    Entry {
                        size,
                        seq,
                        pins: old.pins,
                    },
                );
            }
            None => self.insert(hash.clone(), size, false),
        }
    }

    fn remove(&mut self, hash: &CacheHash) {
        if let Some(old) = self.entries.remove(hash) {
            self.order.remove(&(old.seq, hash.clone()));
            self.total_bytes = self.total_bytes.saturating_sub(old.size);
        }
    }

    fn unpin(&mut self, hash: &CacheHash) {
        if let Some(entry) = self.entries.get_mut(hash) {
            entry.pins = entry.pins.saturating_sub(1);
        }
    }

    fn pop_evictions(&mut self, max_bytes: u64) -> Vec<CacheHash> {
        std::iter::from_fn(|| {
            (self.total_bytes > max_bytes)
                .then(|| {
                    self.order
                        .iter()
                        .find(|(_, hash)| self.entries.get(hash).is_some_and(|e| e.pins == 0))
                        .map(|(_, hash)| hash.clone())
                })
                .flatten()
                .inspect(|hash| self.remove(hash))
        })
        .collect()
    }
}

// --- [SERVICES] ------------------------------------------------------------------------

#[derive(Debug)]
pub(crate) struct TempFileGuard {
    path: PathBuf,
    armed: bool,
}

impl TempFileGuard {
    pub(crate) fn path(&self) -> &Path {
        &self.path
    }

    fn disarm(mut self) {
        self.armed = false;
    }
}

impl Drop for TempFileGuard {
    fn drop(&mut self) {
        if self.armed {
            _ = std::fs::remove_file(&self.path);
        }
    }
}

#[derive(Debug)]
pub(crate) struct PutReservation {
    cache: Arc<DiskCache>,
    hash: CacheHash,
}

impl Drop for PutReservation {
    fn drop(&mut self) {
        let mut index = self.cache.lock_index();
        index.in_flight.remove(&self.hash);
    }
}

#[derive(Debug)]
pub(crate) struct PinGuard {
    cache: Arc<DiskCache>,
    hash: CacheHash,
}

impl Drop for PinGuard {
    fn drop(&mut self) {
        let over_cap = {
            let mut index = self.cache.lock_index();
            index.unpin(&self.hash);
            index.total_bytes > self.cache.max_bytes
        };
        if over_cap {
            self.cache.evict_notify.notify_one();
        }
    }
}

#[derive(Debug)]
pub(crate) struct DiskCache {
    root: PathBuf,
    tmp_dir: PathBuf,
    max_bytes: u64,
    index: Mutex<LruIndex>,
    evict_notify: Notify,
    temp_counter: AtomicU64,
}

impl DiskCache {
    pub(crate) async fn open_and_hydrate(
        root: PathBuf,
        max_bytes: u64,
    ) -> Result<Arc<Self>, CacheError> {
        let tmp_dir = root.join(TMP_DIR_NAME);
        fs::create_dir_all(&tmp_dir)
            .await
            .map_err(|source| CacheError::Disk {
                path: tmp_dir.clone(),
                source,
            })?;

        let scan_root = root.clone();
        let scan_tmp = tmp_dir.clone();
        let hydrated = tokio::task::spawn_blocking(move || scan_disk(&scan_root, &scan_tmp))
            .await
            .map_err(|err| CacheError::Remote {
                operation: "hydrate_disk_cache",
                detail: err.to_string(),
            })??;

        let over_cap = hydrated.total_bytes > max_bytes;
        let cache = Arc::new(Self {
            root,
            tmp_dir,
            max_bytes,
            index: Mutex::new(hydrated),
            evict_notify: Notify::new(),
            temp_counter: AtomicU64::new(0),
        });
        if over_cap {
            cache.evict_notify.notify_one();
        }
        Ok(cache)
    }

    pub(crate) const fn max_bytes(&self) -> u64 {
        self.max_bytes
    }

    pub(crate) fn stats(&self) -> DiskStats {
        let index = self.lock_index();
        DiskStats {
            total_bytes: index.total_bytes,
            entries: index.entries.len(),
        }
    }

    pub(crate) fn object_path(&self, hash: &CacheHash) -> PathBuf {
        hash.object_path(&self.root)
    }

    pub(crate) fn begin_put(
        self: &Arc<Self>,
        hash: &CacheHash,
    ) -> Result<PutReservation, CacheError> {
        let mut index = self.lock_index();
        if index.entries.contains_key(hash) || index.in_flight.contains(hash) {
            return Err(CacheError::Conflict);
        }
        index.in_flight.insert(hash.clone());
        drop(index);
        Ok(PutReservation {
            cache: Arc::clone(self),
            hash: hash.clone(),
        })
    }

    pub(crate) async fn open_for_read(&self, hash: &CacheHash) -> LocalRead {
        let path = self.object_path(hash);
        let recorded_size = self.lock_index().entries.get(hash).map(|entry| entry.size);
        match File::open(&path).await {
            Ok(file) => match file.metadata().await {
                Ok(meta)
                    if meta.is_file()
                        && recorded_size.is_none_or(|expected| expected == meta.len()) =>
                {
                    let size = meta.len();
                    self.lock_index().touch(hash, size);
                    LocalRead::Hit { file, size }
                }
                Ok(meta) => {
                    tracing::warn!(
                        hash = %hash,
                        path = %path.display(),
                        recorded_size = ?recorded_size,
                        disk_size = meta.len(),
                        is_file = meta.is_file(),
                        "local cache entry size mismatch or invalid file type"
                    );
                    self.evict_corrupt(hash).await;
                    LocalRead::Corrupt
                }
                Err(err) => {
                    tracing::warn!(
                        hash = %hash,
                        path = %path.display(),
                        error = %err,
                        "failed to stat local cache entry"
                    );
                    self.evict_corrupt(hash).await;
                    LocalRead::Corrupt
                }
            },
            Err(source) if source.kind() == io::ErrorKind::NotFound => {
                self.lock_index().remove(hash);
                LocalRead::Miss
            }
            Err(err) => {
                tracing::warn!(
                    hash = %hash,
                    path = %path.display(),
                    error = %err,
                    "failed to open local cache entry; evicting and falling back to remote"
                );
                self.evict_corrupt(hash).await;
                LocalRead::Corrupt
            }
        }
    }

    pub(crate) async fn evict_corrupt(&self, hash: &CacheHash) {
        self.lock_index().remove(hash);
        let path = self.object_path(hash);
        if let Err(err) = fs::remove_file(&path).await
            && err.kind() != io::ErrorKind::NotFound
        {
            tracing::warn!(
                hash = %hash,
                path = %path.display(),
                error = %err,
                "failed to unlink corrupt local cache entry"
            );
        }
    }

    pub(crate) async fn create_temp(
        &self,
        prefix: &str,
        hash: &CacheHash,
    ) -> Result<(File, TempFileGuard), CacheError> {
        let id = self.temp_counter.fetch_add(1, Ordering::Relaxed);
        let path = self
            .tmp_dir
            .join(format!("{prefix}-{}-{id}.tmp", hash.as_str()));
        let file = File::create(&path)
            .await
            .map_err(|source| CacheError::Disk {
                path: path.clone(),
                source,
            })?;
        Ok((file, TempFileGuard { path, armed: true }))
    }

    pub(crate) async fn commit_temp(
        self: &Arc<Self>,
        hash: CacheHash,
        tmp: TempFileGuard,
        size: u64,
        pin: bool,
    ) -> Result<(PathBuf, Option<PinGuard>), CacheError> {
        let target = self.object_path(&hash);
        if let Some(parent) = target.parent() {
            fs::create_dir_all(parent)
                .await
                .map_err(|source| CacheError::Disk {
                    path: parent.to_path_buf(),
                    source,
                })?;
        }
        fs::rename(tmp.path(), &target)
            .await
            .map_err(|source| CacheError::Disk {
                path: target.clone(),
                source,
            })?;
        tmp.disarm();

        let over_cap = {
            let mut index = self.lock_index();
            index.insert(hash.clone(), size, pin);
            index.total_bytes > self.max_bytes
        };
        if over_cap {
            self.evict_notify.notify_one();
        }
        let guard = pin.then(|| PinGuard {
            cache: Arc::clone(self),
            hash,
        });
        Ok((target, guard))
    }

    pub(crate) async fn probe_writable(&self) -> Result<(), CacheError> {
        let id = self.temp_counter.fetch_add(1, Ordering::Relaxed);
        let path = self.tmp_dir.join(format!("{HEALTH_PROBE_PREFIX}{id}"));
        let mut file = File::create(&path)
            .await
            .map_err(|source| CacheError::Disk {
                path: path.clone(),
                source,
            })?;
        file.write_all(b"ok")
            .await
            .map_err(|source| CacheError::Disk {
                path: path.clone(),
                source,
            })?;
        file.flush().await.map_err(|source| CacheError::Disk {
            path: path.clone(),
            source,
        })?;
        drop(file);
        fs::remove_file(&path)
            .await
            .map_err(|source| CacheError::Disk { path, source })
    }

    pub(crate) async fn run_evictor(
        self: Arc<Self>,
        sweep_interval: Duration,
        shutdown: watch::Receiver<bool>,
    ) {
        stream::unfold((), move |()| {
            let cache = Arc::clone(&self);
            let mut stop = shutdown.clone();
            async move {
                if *stop.borrow() {
                    return None;
                }
                cache.evict_pass().await;
                let keep_running = tokio::select! {
                    () = cache.evict_notify.notified() => true,
                    () = tokio::time::sleep(sweep_interval) => true,
                    changed = stop.changed() => changed.is_ok() && !*stop.borrow(),
                };
                keep_running.then_some(((), ()))
            }
        })
        .for_each(|()| async {})
        .await;
    }

    async fn evict_pass(&self) {
        let doomed = {
            let mut index = self.lock_index();
            index.pop_evictions(self.max_bytes)
        };
        if doomed.is_empty() {
            return;
        }
        let evicted_count = doomed.len();
        stream::iter(doomed)
            .for_each_concurrent(EVICT_DELETE_CONCURRENCY, |hash| {
                let path = self.object_path(&hash);
                async move {
                    if let Err(err) = fs::remove_file(&path).await
                        && err.kind() != io::ErrorKind::NotFound
                    {
                        tracing::warn!(path = %path.display(), error = %err, "failed to unlink evicted cache entry");
                    }
                }
            })
            .await;
        let stats = self.stats();
        tracing::info!(
            evicted = evicted_count,
            total_bytes = stats.total_bytes,
            entries = stats.entries,
            "completed local cache eviction pass"
        );
    }

    fn lock_index(&self) -> std::sync::MutexGuard<'_, LruIndex> {
        self.index
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }
}

// --- [OPERATIONS] ----------------------------------------------------------------------

fn scan_disk(root: &Path, tmp_dir: &Path) -> Result<LruIndex, CacheError> {
    if let Ok(stale) = std::fs::read_dir(tmp_dir) {
        stale
            .flatten()
            .map(|entry| entry.path())
            .for_each(|path| _ = std::fs::remove_file(path));
    }

    let shards = std::fs::read_dir(root)
        .map_err(|source| CacheError::Disk {
            path: root.to_path_buf(),
            source,
        })?
        .flatten()
        .filter_map(|entry| {
            let file_type = entry.file_type().ok()?;
            let name = entry.file_name();
            let text = name.to_str()?;
            (file_type.is_dir() && !text.starts_with('.')).then(|| entry.path())
        })
        .collect::<Vec<_>>();

    let mut discovered = shards
        .into_iter()
        .flat_map(|shard| std::fs::read_dir(shard).into_iter().flatten())
        .flatten()
        .filter_map(|entry| {
            let meta = entry.metadata().ok()?;
            if !meta.is_file() {
                return None;
            }
            let name = entry.file_name();
            let hash = CacheHash::parse(name.to_str()?).ok()?;
            let stamp = meta
                .accessed()
                .or_else(|_| meta.modified())
                .ok()
                .and_then(|time| time.duration_since(UNIX_EPOCH).ok())
                .map_or(0, |dur| dur.as_nanos());
            Some((stamp, hash, meta.len()))
        })
        .collect::<Vec<_>>();

    discovered.sort_by_key(|(stamp, _, _)| *stamp);

    let index = discovered
        .into_iter()
        .fold(LruIndex::default(), |mut acc, (_, hash, size)| {
            acc.insert(hash, size, false);
            acc
        });

    tracing::info!(
        root = %root.display(),
        entries = index.entries.len(),
        total_bytes = index.total_bytes,
        "hydrated local cache index"
    );
    Ok(index)
}
