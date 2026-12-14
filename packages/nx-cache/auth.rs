use axum::http::{HeaderMap, header};
use sha2::{Digest, Sha256};
use subtle::ConstantTimeEq;

use crate::error::CacheError;

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum AccessLevel {
    Read,
    ReadWrite,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Operation {
    Read,
    Write,
}

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone)]
struct TokenDigest([u8; 32]);

impl TokenDigest {
    fn of(raw: &str) -> Self {
        Self(Sha256::digest(raw.as_bytes()).into())
    }

    fn matches(&self, other: &Self) -> bool {
        bool::from(self.0.ct_eq(&other.0))
    }
}

#[derive(Debug, Clone)]
pub(crate) struct Authorizer {
    write: TokenDigest,
    read: Option<TokenDigest>,
}

impl Authorizer {
    pub(crate) fn new(write: &str, read: Option<&str>) -> Self {
        Self {
            write: TokenDigest::of(write),
            read: read.map(TokenDigest::of),
        }
    }

    pub(crate) fn authorize(
        &self,
        headers: &HeaderMap,
        operation: Operation,
    ) -> Result<AccessLevel, CacheError> {
        let token = headers
            .get(header::AUTHORIZATION)
            .and_then(|value| value.to_str().ok())
            .and_then(|value| value.strip_prefix("Bearer "))
            .filter(|token| !token.is_empty())
            .ok_or(CacheError::Unauthorized)?;
        let provided = TokenDigest::of(token);
        let read_write_match = self.write.matches(&provided);
        let read_only_match = self
            .read
            .as_ref()
            .is_some_and(|expected| expected.matches(&provided));

        match (read_write_match, read_only_match, operation) {
            (true, _, _) => Ok(AccessLevel::ReadWrite),
            (false, true, Operation::Read) => Ok(AccessLevel::Read),
            (false, true, Operation::Write) => Err(CacheError::Forbidden),
            (false, false, _) => Err(CacheError::Unauthorized),
        }
    }
}
