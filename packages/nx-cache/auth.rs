use axum::http::{HeaderMap, header};
use sha2::{Digest, Sha256};
use subtle::ConstantTimeEq;

use crate::error::CacheError;

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone)]
pub(crate) struct Authorizer([u8; 32]);

impl Authorizer {
    pub(crate) fn new(token: &str) -> Self {
        Self(Sha256::digest(token).into())
    }

    pub(crate) fn authorize(&self, headers: &HeaderMap) -> Result<(), CacheError> {
        headers
            .get(header::AUTHORIZATION)
            .and_then(|value| value.to_str().ok())
            .and_then(|value| value.strip_prefix("Bearer "))
            .filter(|token| bool::from(Sha256::digest(token).as_slice().ct_eq(&self.0)))
            .map(drop)
            .ok_or(CacheError::Unauthorized)
    }
}
