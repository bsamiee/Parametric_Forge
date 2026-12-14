use std::fmt;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use crate::error::CacheError;

// --- [CONSTANTS] -----------------------------------------------------------------------

const MIN_HASH_LEN: usize = 2;
const MAX_HASH_LEN: usize = 128;

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash)]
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

    pub(crate) fn shard_prefix(&self) -> &str {
        self.0.get(..MIN_HASH_LEN).unwrap_or(self.as_str())
    }

    pub(crate) fn object_path(&self, root: &Path) -> PathBuf {
        root.join(self.shard_prefix()).join(self.as_str())
    }
}

impl fmt::Display for CacheHash {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.as_str())
    }
}
