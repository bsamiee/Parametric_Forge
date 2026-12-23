use std::fmt::{self, Display};
use std::io;
use std::iter;
use std::sync::Arc;

use aws_s3_transfer::error::ErrorKind;
use axum::http::{StatusCode, header};
use axum::response::{IntoResponse, Response};
use thiserror::Error;
use tokio::task::JoinError;

// --- [ERRORS] --------------------------------------------------------------------------

#[derive(Debug, Error)]
pub(crate) enum CacheError {
    #[error("unauthorized request")]
    Unauthorized,
    #[error("invalid cache hash")]
    InvalidHash,
    #[error("artifact already exists")]
    Conflict,
    #[error("artifact exceeds maximum object size")]
    PayloadTooLarge,
    #[error("artifact not found")]
    NotFound,
    #[error("request body ended early: {0}")]
    Body(axum::Error),
    #[error("disk operation failed: {0}")]
    Disk(#[from] io::Error),
    #[error("object storage failed: {}", causes(.0))]
    Remote(#[from] aws_s3_transfer::error::Error),
    #[error("service stopped before the work finished: {0}")]
    Stopped(#[from] JoinError),
    #[error(transparent)]
    Fill(Arc<Self>),
}

impl CacheError {
    pub(crate) fn status(&self) -> StatusCode {
        match self {
            Self::Unauthorized => StatusCode::UNAUTHORIZED,
            Self::InvalidHash | Self::Body(_) => StatusCode::BAD_REQUEST,
            Self::Conflict => StatusCode::CONFLICT,
            Self::PayloadTooLarge => StatusCode::PAYLOAD_TOO_LARGE,
            Self::NotFound => StatusCode::NOT_FOUND,
            Self::Disk(_) | Self::Remote(_) => StatusCode::BAD_GATEWAY,
            Self::Stopped(_) => StatusCode::SERVICE_UNAVAILABLE,
            Self::Fill(cause) => cause.status(),
        }
    }

    pub(crate) fn is_io(&self) -> bool {
        match self {
            Self::Disk(_) => true,
            Self::Remote(error) => matches!(error.kind(), ErrorKind::IOError),
            _ => false,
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

// --- [OPERATIONS] ----------------------------------------------------------------------

fn causes(error: &impl std::error::Error) -> impl Display {
    fmt::from_fn(move |formatter| {
        write!(formatter, "{error}")?;
        iter::successors(error.source(), |cause| cause.source())
            .try_for_each(|cause| write!(formatter, ": {cause}"))
    })
}
