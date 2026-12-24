use std::fmt;
use std::fs::File;
use std::io::{self, BufRead, BufReader};
use std::iter;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use md5::Md5;
use sha2::{Digest, Sha256};

use crate::disk::BUFFER_BYTES;
use crate::error::CacheError;

// --- [CONSTANTS] -----------------------------------------------------------------------

const MIN_HASH_LEN: usize = 2;
const MAX_HASH_LEN: usize = 128;

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub(crate) struct CacheHash(Arc<str>);

impl CacheHash {
    pub(crate) fn parse(raw: &str) -> Result<Self, CacheError> {
        let valid_len = (MIN_HASH_LEN..=MAX_HASH_LEN).contains(&raw.len());
        let valid_chars = raw
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_'));
        (valid_len && valid_chars)
            .then(|| Self(Arc::from(raw)))
            .ok_or(CacheError::InvalidHash)
    }

    pub(crate) fn as_str(&self) -> &str {
        &self.0
    }

    pub(crate) fn object_path(&self, root: &Path) -> PathBuf {
        let shard = self.0.get(..MIN_HASH_LEN).unwrap_or(&self.0);
        root.join(shard).join(self.as_str())
    }
}

impl fmt::Display for CacheHash {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.as_str())
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct ContentDigest([u8; 32]);

impl ContentDigest {
    pub(crate) fn file(path: &Path, expected_size: u64) -> io::Result<Self> {
        hash_file::<Sha256>(path, expected_size).map(|hasher| Self(hasher.finalize().into()))
    }

    pub(crate) fn matches_hex(self, raw: &str) -> bool {
        parse_hex::<32>(raw) == Some(self.0)
    }
}

impl From<[u8; 32]> for ContentDigest {
    fn from(bytes: [u8; 32]) -> Self {
        Self(bytes)
    }
}

impl fmt::Display for ContentDigest {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(&hex::encode(self.0))
    }
}

// --- [OPERATIONS] ----------------------------------------------------------------------

pub(crate) fn md5_file(path: &Path, expected_size: u64) -> io::Result<[u8; 16]> {
    hash_file::<Md5>(path, expected_size).map(|hasher| hasher.finalize().into())
}

pub(crate) fn parse_md5_etag(raw: &str) -> Option<[u8; 16]> {
    let trimmed = raw
        .strip_prefix('"')
        .and_then(|value| value.strip_suffix('"'))
        .unwrap_or(raw);
    parse_hex(trimmed)
}

fn hash_file<D: Digest>(path: &Path, expected_size: u64) -> io::Result<D> {
    let file = File::open(path)?;
    (file.metadata()?.len() == expected_size)
        .then_some(())
        .ok_or_else(|| io::Error::from(io::ErrorKind::InvalidData))?;
    let capacity =
        usize::try_from(expected_size).map_or(BUFFER_BYTES, |len| len.clamp(1, BUFFER_BYTES));
    let mut reader = BufReader::with_capacity(capacity, file);
    let mut hasher = D::new();
    let total = iter::from_fn(|| match reader.fill_buf() {
        Ok([]) => None,
        Ok(chunk) => {
            let len = chunk.len();
            hasher.update(chunk);
            reader.consume(len);
            Some(Ok(len as u64))
        }
        Err(error) if error.kind() == io::ErrorKind::Interrupted => Some(Ok(0)),
        Err(error) => Some(Err(error)),
    })
    .try_fold(0_u64, |total, chunk| chunk.map(|len| total + len))?;
    (total == expected_size)
        .then_some(hasher)
        .ok_or_else(|| io::Error::from(io::ErrorKind::InvalidData))
}

fn parse_hex<const N: usize>(raw: &str) -> Option<[u8; N]> {
    let mut out = [0_u8; N];
    hex::decode_to_slice(raw, &mut out).ok().map(|()| out)
}
