use std::fmt;
use std::fs::File;
use std::io::{self, BufRead, BufReader};
use std::iter;
use std::path::{Path, PathBuf};
use std::sync::Arc;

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
        let mut reader = BufReader::with_capacity(BUFFER_BYTES, File::open(path)?);
        let mut hasher = Sha256::new();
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
            .then(|| Self(hasher.finalize().into()))
            .ok_or_else(|| io::Error::from(io::ErrorKind::InvalidData))
    }

    pub(crate) fn matches_hex(self, raw: &str) -> bool {
        let (pairs, tail) = raw.as_bytes().as_chunks::<2>();
        tail.is_empty()
            && pairs.len() == self.0.len()
            && pairs.iter().zip(self.0).all(|(&[hi, lo], byte)| {
                hex_nibble(hi).zip(hex_nibble(lo)) == Some((byte >> 4, byte & 0x0f))
            })
    }
}

impl From<[u8; 32]> for ContentDigest {
    fn from(bytes: [u8; 32]) -> Self {
        Self(bytes)
    }
}

impl fmt::Display for ContentDigest {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        self.0
            .iter()
            .try_for_each(|byte| write!(formatter, "{byte:02x}"))
    }
}

// --- [OPERATIONS] ----------------------------------------------------------------------

const fn hex_nibble(byte: u8) -> Option<u8> {
    match byte {
        b'0'..=b'9' => Some(byte - b'0'),
        b'a'..=b'f' => Some(byte - b'a' + 10),
        b'A'..=b'F' => Some(byte - b'A' + 10),
        _ => None,
    }
}
