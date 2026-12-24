use std::fmt;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use crate::error::CacheError;

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub(crate) struct CacheHash(Arc<str>);

impl CacheHash {
    pub(crate) fn parse(raw: &str) -> Result<Self, CacheError> {
        ((2..=128).contains(&raw.len())
            && raw
                .bytes()
                .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_')))
        .then(|| Self(Arc::from(raw)))
        .ok_or(CacheError::InvalidHash)
    }

    pub(crate) fn object_path(&self, root: &Path) -> PathBuf {
        let shard = self.0.get(..2).unwrap_or(&self.0);
        root.join(shard).join(&*self.0)
    }
}

impl fmt::Display for CacheHash {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(&self.0)
    }
}
