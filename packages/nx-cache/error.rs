use std::io::{self, ErrorKind};

use axum::http::{StatusCode, header};
use axum::response::{IntoResponse, Response};
use thiserror::Error;
use tokio::task::JoinError;

// --- [ERRORS] --------------------------------------------------------------------------

#[derive(Debug, Error)]
pub(crate) enum CacheError {
    #[error("unauthorized request")]
    Unauthorized,
    #[error("anonymous access is read-only")]
    Anonymous,
    #[error("invalid cache hash")]
    InvalidHash,
    #[error("artifact already exists")]
    Conflict,
    #[error("artifact not found")]
    NotFound,
    #[error("artifact is no complete gzip archive: {0}")]
    Archive(io::Error),
    #[error("disk operation failed: {0}")]
    Disk(io::Error),
    #[error("service stopped before the work finished: {0}")]
    Stopped(#[from] JoinError),
}

impl CacheError {
    pub(crate) const fn status(&self) -> StatusCode {
        match self {
            Self::Unauthorized => StatusCode::UNAUTHORIZED,
            Self::Anonymous => StatusCode::FORBIDDEN,
            Self::InvalidHash | Self::Archive(_) => StatusCode::BAD_REQUEST,
            Self::Conflict => StatusCode::CONFLICT,
            Self::NotFound => StatusCode::NOT_FOUND,
            Self::Stopped(_) => StatusCode::SERVICE_UNAVAILABLE,
            Self::Disk(_) => StatusCode::BAD_GATEWAY,
        }
    }
}

impl From<io::Error> for CacheError {
    fn from(error: io::Error) -> Self {
        match error.kind() {
            ErrorKind::NotFound => Self::NotFound,
            ErrorKind::AlreadyExists => Self::Conflict,
            ErrorKind::ConnectionAborted
            | ErrorKind::InvalidData
            | ErrorKind::InvalidInput
            | ErrorKind::UnexpectedEof => Self::Archive(error),
            _ => Self::Disk(error),
        }
    }
}

impl IntoResponse for CacheError {
    fn into_response(self) -> Response {
        (
            self.status(),
            [(header::CONTENT_TYPE, "text/plain")],
            self.to_string(),
        )
            .into_response()
    }
}
