use std::fs::{self, File};
use std::io::{self, BufRead, ErrorKind, Read, Seek, Write};
use std::os::unix::fs::MetadataExt;
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, TryLockError};
use std::time::SystemTime;

use blake3::Hasher;
use flate2::bufread::MultiGzDecoder;
use flate2::write::DeflateEncoder;
use flate2::{Compression, CrcReader};
use rustix::fs::{CWD, RenameFlags};
use rustix::io::Errno;
use tar::Header;
use tempfile::{NamedTempFile, TempDir};
use walkdir::WalkDir;

use crate::error::CacheError;

// --- [CONSTANTS] -----------------------------------------------------------------------

pub(crate) const GZIP_HEADER: [u8; 10] = [0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff];
const LAST_BLOCK: [u8; 2] = [3, 0];
const RECORD_BYTES: usize = 512;
const RUN_BYTES: usize = 1 << 20;

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug)]
pub(crate) enum Key {
    Result(String),
    File(PathBuf),
}

impl Key {
    pub(crate) fn result(hash: String) -> Result<Self, CacheError> {
        ((2..=128).contains(&hash.len())
            && hash
                .bytes()
                .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_')))
        .then_some(Self::Result(hash))
        .ok_or(CacheError::InvalidKey)
    }

    pub(crate) fn file(path: String) -> Result<Self, CacheError> {
        let path = PathBuf::from(path);
        path.components()
            .map(|part| matches!(part, Component::Normal(_)).then_some(1))
            .sum::<Option<usize>>()
            .filter(|parts| *parts > 1)
            .map(|_| Self::File(path))
            .ok_or(CacheError::InvalidKey)
    }
}

#[derive(Debug)]
pub(crate) enum Stored {
    Result(Vec<(PathBuf, u64)>),
    File(File, u64),
}

#[derive(Debug)]
struct Parts<'store> {
    store: &'store Store,
    folder: TempDir,
    count: usize,
    run: Vec<u8>,
    fresh: Vec<(PathBuf, PathBuf)>,
    written: u64,
}

impl Parts<'_> {
    fn next(&mut self) -> PathBuf {
        self.count += 1;
        self.folder.path().join(format!("{:08}", self.count))
    }

    fn entry(&mut self, archive: &mut impl Read) -> io::Result<Option<u64>> {
        let start = self.run.len();
        archive
            .take(RECORD_BYTES as u64)
            .read_to_end(&mut self.run)?;
        Ok(self
            .run
            .get(start..)
            .filter(|record| !record.is_empty())
            .map(|record| match record.len() {
                RECORD_BYTES => Header::from_byte_slice(record).entry_size().unwrap_or(0),
                _ => 0,
            }))
    }

    fn inline(&mut self, trailer: &[u8]) -> io::Result<()> {
        let mut file = File::create_new(self.next())?;
        deflate(self.run.as_slice(), &file)?;
        file.write_all(trailer)?;
        self.run.clear();
        self.written += file.metadata()?.len();
        Ok(())
    }

    fn share(&mut self, mut content: impl Read) -> io::Result<()> {
        self.inline(&[])?;
        let mut spool = tempfile::tempfile_in(&self.store.staging)?;
        io::copy(&mut content, &mut spool)?;
        spool.rewind()?;
        let digest = Hasher::new().update_reader(&mut spool)?.finalize();
        let object = sharded(&self.store.objects, &digest.to_hex());
        let part = self.next();
        if fs::hard_link(&object, &part).is_err() {
            spool.rewind()?;
            let file = File::create_new(&part)?;
            deflate(spool, &file)?;
            self.written += file.metadata()?.len();
            self.fresh.push((part, object));
        }
        Ok(())
    }

    fn admit(&mut self) -> io::Result<()> {
        self.fresh.drain(..).try_for_each(|(part, object)| {
            object.parent().map_or(Ok(()), fs::create_dir_all)?;
            let held = part.with_extension("held");
            match fs::hard_link(&part, &object) {
                Err(error) if error.kind() == ErrorKind::AlreadyExists => {
                    fs::hard_link(object, &held)?;
                    fs::rename(held, part)
                }
                linked => linked,
            }
        })
    }
}

// --- [SERVICES] ------------------------------------------------------------------------

#[derive(Debug)]
pub(crate) struct Store {
    root: PathBuf,
    results: PathBuf,
    objects: PathBuf,
    files: PathBuf,
    staging: PathBuf,
    block: u64,
    usage: AtomicU64,
    relieving: Mutex<()>,
}

impl Store {
    pub(crate) fn open(root: PathBuf) -> io::Result<Self> {
        let [results, objects, files, staging] =
            ["results", "objects", "files", "staging"].map(|name| root.join(name));
        fs::create_dir_all(&staging)?;
        fs::remove_dir_all(&staging)?;
        [&results, &objects, &files, &staging]
            .into_iter()
            .try_for_each(fs::create_dir_all)?;
        sweep(&objects)?;
        Ok(Self {
            block: fs::metadata(&root)?.blksize(),
            usage: AtomicU64::new(occupied(&results) + occupied(&files)),
            relieving: Mutex::default(),
            root,
            results,
            objects,
            files,
            staging,
        })
    }

    pub(crate) fn usage(&self) -> u64 {
        self.usage.load(Ordering::Relaxed)
    }

    pub(crate) fn capacity(&self) -> io::Result<u64> {
        self.room().map(|room| self.usage().midpoint(room))
    }

    fn room(&self) -> io::Result<u64> {
        let disk = rustix::fs::statvfs(&self.root)?;
        Ok(disk.f_bavail.saturating_mul(disk.f_frsize))
    }

    pub(crate) fn namespace<'key>(&self, key: &'key Key) -> Option<&'key str> {
        match key {
            Key::Result(_) => Some("nx"),
            Key::File(path) => path
                .iter()
                .next()
                .filter(|folder| self.files.join(folder).is_dir())
                .and_then(|folder| folder.to_str()),
        }
    }

    // --- [READS]

    pub(crate) fn read(&self, key: &Key) -> Result<Stored, CacheError> {
        match key {
            Key::Result(hash) => {
                let result = sharded(&self.results, hash);
                let mut parts = fs::read_dir(&result)?
                    .map(|part| part.and_then(|part| Ok((part.path(), part.metadata()?.len()))))
                    .collect::<io::Result<Vec<_>>>()?;
                parts.sort_unstable();
                File::open(result)?.set_modified(SystemTime::now())?;
                Ok(Stored::Result(parts))
            }
            Key::File(path) => {
                let file = File::open(self.files.join(path))?;
                let size = Some(file.metadata()?)
                    .filter(fs::Metadata::is_file)
                    .ok_or(CacheError::NotFound)?
                    .len();
                file.set_modified(SystemTime::now())?;
                Ok(Stored::File(file, size))
            }
        }
    }

    // --- [WRITES]

    pub(crate) fn write(&self, key: &Key, mut body: impl BufRead) -> Result<(), CacheError> {
        match key {
            Key::Result(hash) => self.unpack(hash, body)?,
            Key::File(path) => {
                let file = self.files.join(path);
                let mut spool = NamedTempFile::new_in(&self.staging)?;
                let written = io::copy(&mut body, &mut spool)?;
                let replaced = fs::metadata(&file).map_or(0, |held| held.len());
                file.parent().map_or(Ok(()), fs::create_dir_all)?;
                spool.persist(file).map_err(|refused| refused.error)?;
                self.usage
                    .update(Ordering::Relaxed, Ordering::Relaxed, |held| {
                        (held + written).saturating_sub(replaced)
                    });
            }
        }
        Ok(self.relieve()?)
    }

    fn unpack(&self, hash: &str, mut body: impl BufRead) -> Result<(), CacheError> {
        let result = sharded(&self.results, hash);
        if result.exists() {
            io::copy(&mut body, &mut io::sink())?;
            return Err(CacheError::Conflict);
        }
        let mut archive = CrcReader::new(MultiGzDecoder::new(body));
        let mut parts = Parts {
            store: self,
            folder: TempDir::new_in(&self.staging)?,
            count: 0,
            run: Vec::new(),
            fresh: Vec::new(),
            written: 0,
        };
        while let Some(size) = parts.entry(&mut archive)? {
            let mut content = archive.by_ref().take(size);
            if size > self.block {
                parts.share(content)?;
            } else {
                content.read_to_end(&mut parts.run)?;
            }
            archive
                .by_ref()
                .take(size.wrapping_neg() % RECORD_BYTES as u64)
                .read_to_end(&mut parts.run)?;
            (parts.run.len() > RUN_BYTES)
                .then(|| parts.inline(&[]))
                .transpose()?;
        }
        let crc = archive.crc();
        let checks = [crc.sum(), crc.amount()].map(u32::to_le_bytes);
        parts.inline(&[&LAST_BLOCK, checks.as_flattened()].concat())?;
        parts.admit()?;
        rustix::fs::syncfs(File::open(parts.folder.path())?).map_err(io::Error::from)?;
        result.parent().map_or(Ok(()), fs::create_dir_all)?;
        rustix::fs::renameat_with(
            CWD,
            parts.folder.path(),
            CWD,
            &result,
            RenameFlags::NOREPLACE,
        )
        .map_err(|error| match error {
            Errno::EXIST => CacheError::Conflict,
            error => io::Error::from(error).into(),
        })?;
        self.usage.fetch_add(parts.written, Ordering::Relaxed);
        Ok(())
    }

    fn relieve(&self) -> io::Result<()> {
        let (usage, room) = (self.usage(), self.room()?);
        match self.relieving.try_lock() {
            Ok(_relieving) if usage > room => {
                let excess = (usage - room) / 2 + usage / 10;
                let [folder, file]: [fn(PathBuf) -> io::Result<()>; 2] =
                    [fs::remove_dir_all, fs::remove_file];
                let results = WalkDir::new(&self.results).min_depth(2).max_depth(2);
                let files = WalkDir::new(&self.files)
                    .into_iter()
                    .filter(|held| held.as_ref().is_ok_and(|held| held.file_type().is_file()));
                let mut entries = results
                    .into_iter()
                    .map(|result| (result, folder))
                    .chain(files.map(|held| (held, file)))
                    .map(|(entry, remove)| {
                        let entry = entry?;
                        Ok((entry.metadata()?.modified()?, entry.into_path(), remove))
                    })
                    .collect::<io::Result<Vec<_>>>()?;
                entries.sort_unstable_by(|(read, entry, _), (other, path, _)| {
                    (read, entry).cmp(&(other, path))
                });
                entries
                    .into_iter()
                    .scan(0, |freed, (_, entry, remove)| {
                        (*freed < excess).then(|| {
                            *freed += occupied(&entry);
                            (entry, remove)
                        })
                    })
                    .try_for_each(|(entry, remove)| remove(entry))?;
                sweep(&self.objects)?;
                self.usage.store(
                    occupied(&self.results) + occupied(&self.files),
                    Ordering::Relaxed,
                );
                tracing::info!(
                    before = usage,
                    usage = self.usage(),
                    "made room on the disk"
                );
                Ok(())
            }
            Ok(_) | Err(TryLockError::WouldBlock | TryLockError::Poisoned(_)) => Ok(()),
        }
    }
}

// --- [OPERATIONS] ----------------------------------------------------------------------

fn sharded(root: &Path, name: &str) -> PathBuf {
    root.join(name.get(..2).unwrap_or(name)).join(name)
}

fn files(root: &Path) -> impl Iterator<Item = (PathBuf, fs::Metadata)> + use<> {
    WalkDir::new(root)
        .into_iter()
        .filter_map(|entry| {
            let entry = entry.ok()?;
            let metadata = entry.metadata().ok()?;
            Some((entry.into_path(), metadata))
        })
        .filter(|(_, metadata)| metadata.is_file())
}

fn occupied(entries: &Path) -> u64 {
    files(entries)
        .map(|(_, part)| part.len() / part.nlink().saturating_sub(1).max(1))
        .sum()
}

fn sweep(objects: &Path) -> io::Result<()> {
    files(objects)
        .filter(|(_, object)| object.nlink() == 1)
        .try_for_each(|(path, _)| fs::remove_file(path))
}

fn deflate(mut content: impl Read, file: &File) -> io::Result<()> {
    let target: Box<dyn Write> = Box::new(file.try_clone()?);
    let mut encoder = DeflateEncoder::new(target, Compression::default());
    io::copy(&mut content, &mut encoder)?;
    encoder.flush()?;
    *encoder.get_mut() = Box::new(io::sink());
    Ok(())
}
