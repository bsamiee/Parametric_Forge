// --- [IMPORTS] ---------------------------------------------------------------------------

use std::fmt::Write as _;
use std::fs::{self, File, OpenOptions, Permissions};
use std::io::Write;
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::process;
use std::sync::atomic::{AtomicU64, Ordering};

use sha2::{Digest, Sha256};
use thiserror::Error;

// --- [CONSTANTS] -------------------------------------------------------------------------

const DIR_MODE_PRIVATE: u32 = 0o700;
const FILE_MODE_PRIVATE: u32 = 0o600;
static TMP_SEQ: AtomicU64 = AtomicU64::new(0);

// --- [ERRORS] ----------------------------------------------------------------------------

#[derive(Debug, Error)]
pub(crate) enum TrustError {
    #[error("I/O failure at {path}: {source}")]
    Io {
        path: PathBuf,
        #[source]
        source: std::io::Error,
    },
    #[error("unable to resolve home directory for XDG fallback")]
    MissingHome,
}

// --- [MODELS] ----------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum TrustState {
    Allowed,
    Denied,
    Untrusted,
}

#[derive(Debug, Clone)]
pub(crate) struct StorageDirs {
    pub(crate) cache_root: PathBuf,
    pub(crate) state_root: PathBuf,
}

impl StorageDirs {
    pub(crate) fn resolve(
        xdg_cache: Option<&str>,
        xdg_state: Option<&str>,
        home: Option<&str>,
    ) -> Result<Self, TrustError> {
        let resolve_dir = |explicit: Option<&str>, suffix: &str| -> Result<PathBuf, TrustError> {
            explicit
                .filter(|val| !val.is_empty())
                .map(PathBuf::from)
                .map_or_else(
                    || {
                        home.filter(|val| !val.is_empty())
                            .map(|dir| Path::new(dir).join(suffix))
                            .ok_or(TrustError::MissingHome)
                    },
                    Ok,
                )
        };
        Ok(Self {
            cache_root: resolve_dir(xdg_cache, ".cache")?.join("flakenv"),
            state_root: resolve_dir(xdg_state, ".local/state")?.join("flakenv"),
        })
    }

    pub(crate) fn allow_dir(&self) -> PathBuf {
        self.state_root.join("allow")
    }

    pub(crate) fn routes_dir(&self) -> PathBuf {
        self.cache_root.join("routes")
    }

    pub(crate) fn layouts_dir(&self) -> PathBuf {
        self.cache_root.join("layouts")
    }

    pub(crate) fn fast_dir(&self) -> PathBuf {
        self.cache_root.join("fast")
    }
}

// --- [OPERATIONS] ------------------------------------------------------------------------

pub(crate) fn sha256_hex(chunks: &[&[u8]]) -> String {
    let digest = chunks
        .iter()
        .fold(Sha256::new(), |mut hasher, chunk| {
            hasher.update(chunk);
            hasher
        })
        .finalize();
    let mut out = String::with_capacity(digest.len() * 2);
    for byte in digest {
        let _ = write!(out, "{byte:02x}");
    }
    out
}

pub(crate) fn hash_flake_inputs(root: &Path) -> Result<String, TrustError> {
    let flake_nix = root.join("flake.nix");
    let flake_lock = root.join("flake.lock");
    let nix_bytes = fs::read(&flake_nix).map_err(|source| TrustError::Io {
        path: flake_nix,
        source,
    })?;
    let lock_bytes = fs::read(&flake_lock).map_err(|source| TrustError::Io {
        path: flake_lock,
        source,
    })?;
    Ok(sha256_hex(&[&nix_bytes, b"\0", &lock_bytes]))
}

pub(crate) fn ensure_dir_private(dir: &Path) -> Result<(), TrustError> {
    fs::create_dir_all(dir).map_err(|source| TrustError::Io {
        path: dir.to_path_buf(),
        source,
    })?;
    fs::set_permissions(dir, Permissions::from_mode(DIR_MODE_PRIVATE)).map_err(|source| {
        TrustError::Io {
            path: dir.to_path_buf(),
            source,
        }
    })
}

pub(crate) fn write_atomic_private(path: &Path, content: &[u8]) -> Result<(), TrustError> {
    if let Some(parent) = path.parent() {
        ensure_dir_private(parent)?;
    }
    let seq = TMP_SEQ.fetch_add(1, Ordering::Relaxed);
    let pid = process::id();
    let file_name = path
        .file_name()
        .map_or_else(|| "tmp".to_owned(), |n| n.to_string_lossy().into_owned());
    let tmp_path = path.with_file_name(format!(".{file_name}.{pid}.{seq}.tmp"));

    let write_res = OpenOptions::new()
        .create_new(true)
        .write(true)
        .mode(FILE_MODE_PRIVATE)
        .open(&tmp_path)
        .and_then(|mut file| {
            file.write_all(content)?;
            file.sync_all()
        });
    if let Err(source) = write_res {
        let _ = fs::remove_file(&tmp_path);
        return Err(TrustError::Io {
            path: tmp_path,
            source,
        });
    }
    fs::set_permissions(&tmp_path, Permissions::from_mode(FILE_MODE_PRIVATE)).map_err(
        |source| {
            let _ = fs::remove_file(&tmp_path);
            TrustError::Io {
                path: tmp_path.clone(),
                source,
            }
        },
    )?;
    fs::rename(&tmp_path, path).map_err(|source| {
        let _ = fs::remove_file(&tmp_path);
        TrustError::Io {
            path: path.to_path_buf(),
            source,
        }
    })
}

pub(crate) fn with_file_lock<T, E, F>(lock_path: &Path, action: F) -> Result<T, E>
where
    E: From<TrustError>,
    F: FnOnce() -> Result<T, E>,
{
    if let Some(parent) = lock_path.parent() {
        ensure_dir_private(parent)?;
    }
    let lock_file = OpenOptions::new()
        .create(true)
        .read(true)
        .write(true)
        .truncate(false)
        .mode(FILE_MODE_PRIVATE)
        .open(lock_path)
        .map_err(|source| {
            E::from(TrustError::Io {
                path: lock_path.to_path_buf(),
                source,
            })
        })?;
    lock_file.lock().map_err(|source| {
        E::from(TrustError::Io {
            path: lock_path.to_path_buf(),
            source,
        })
    })?;
    let outcome = action();
    let _ = File::unlock(&lock_file);
    outcome
}

pub(crate) fn parse_trusted_prefixes(raw: Option<&str>) -> Vec<PathBuf> {
    raw.unwrap_or_default()
        .split(':')
        .filter(|entry| !entry.is_empty())
        .map(PathBuf::from)
        .collect()
}

pub(crate) fn matches_trusted_prefix(root: &Path, prefixes: &[PathBuf]) -> bool {
    prefixes.iter().any(|prefix| {
        let canonical_prefix = fs::canonicalize(prefix).unwrap_or_else(|_| prefix.clone());
        root.starts_with(prefix) || root.starts_with(&canonical_prefix)
    })
}

fn root_entry_key(root: &Path) -> String {
    let canonical = fs::canonicalize(root).unwrap_or_else(|_| root.to_path_buf());
    sha256_hex(&[canonical.to_string_lossy().as_bytes()])
}

pub(crate) fn evaluate_trust(
    dirs: &StorageDirs,
    root: &Path,
    content_hash: &str,
    trusted_prefixes: &[PathBuf],
) -> TrustState {
    let canonical = fs::canonicalize(root).unwrap_or_else(|_| root.to_path_buf());
    let key = root_entry_key(&canonical);
    let allow_dir = dirs.allow_dir();
    if allow_dir.join(format!("{key}.deny")).is_file() {
        return TrustState::Denied;
    }
    if matches_trusted_prefix(&canonical, trusted_prefixes) {
        return TrustState::Allowed;
    }
    let allow_file = allow_dir.join(format!("{key}.allow"));
    match fs::read_to_string(allow_file) {
        Ok(text) if text.lines().next() == Some(content_hash) => TrustState::Allowed,
        Ok(_) | Err(_) => TrustState::Untrusted,
    }
}

pub(crate) fn allow_root(
    dirs: &StorageDirs,
    root: &Path,
    content_hash: &str,
) -> Result<(), TrustError> {
    let canonical = fs::canonicalize(root).unwrap_or_else(|_| root.to_path_buf());
    let key = root_entry_key(&canonical);
    let allow_dir = dirs.allow_dir();
    ensure_dir_private(&allow_dir)?;
    let deny_file = allow_dir.join(format!("{key}.deny"));
    if deny_file.exists() {
        fs::remove_file(&deny_file).map_err(|source| TrustError::Io {
            path: deny_file,
            source,
        })?;
    }
    let body = format!("{content_hash}\n{}\n", canonical.display());
    write_atomic_private(&allow_dir.join(format!("{key}.allow")), body.as_bytes())
}

pub(crate) fn deny_root(dirs: &StorageDirs, root: &Path) -> Result<(), TrustError> {
    let canonical = fs::canonicalize(root).unwrap_or_else(|_| root.to_path_buf());
    let key = root_entry_key(&canonical);
    let allow_dir = dirs.allow_dir();
    ensure_dir_private(&allow_dir)?;
    let allow_file = allow_dir.join(format!("{key}.allow"));
    if allow_file.exists() {
        fs::remove_file(&allow_file).map_err(|source| TrustError::Io {
            path: allow_file,
            source,
        })?;
    }
    let body = format!("{}\n", canonical.display());
    write_atomic_private(&allow_dir.join(format!("{key}.deny")), body.as_bytes())
}

// --- [TESTS] -----------------------------------------------------------------------------

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn boundary_safe_prefix_matching() {
        let prefixes = vec![PathBuf::from("/tmp/dev")];
        assert!(matches_trusted_prefix(Path::new("/tmp/dev"), &prefixes));
        assert!(matches_trusted_prefix(
            Path::new("/tmp/dev/proj"),
            &prefixes
        ));
        assert!(!matches_trusted_prefix(
            Path::new("/tmp/developer/proj"),
            &prefixes
        ));
    }

    #[test]
    fn root_prefix_trusts_everything_unless_denied() -> Result<(), TrustError> {
        let stamp = format!("flakenv-trust-test-{}", process::id());
        let base = std::env::temp_dir().join(stamp);
        let project = base.join("proj");
        fs::create_dir_all(&project).map_err(|source| TrustError::Io {
            path: project.clone(),
            source,
        })?;
        let dirs = StorageDirs {
            cache_root: base.join("cache"),
            state_root: base.join("state"),
        };
        let prefixes = vec![PathBuf::from("/")];
        assert_eq!(
            evaluate_trust(&dirs, &project, "hash1", &prefixes),
            TrustState::Allowed
        );
        deny_root(&dirs, &project)?;
        assert_eq!(
            evaluate_trust(&dirs, &project, "hash1", &prefixes),
            TrustState::Denied
        );
        allow_root(&dirs, &project, "hash1")?;
        assert_eq!(
            evaluate_trust(&dirs, &project, "hash1", &prefixes),
            TrustState::Allowed
        );
        let _ = fs::remove_dir_all(&base);
        Ok(())
    }
}
