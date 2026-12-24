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
    #[error("cache capacity or concurrency limit reached")]
    Overloaded,
    #[error("service is shutting down")]
    Closing,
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
        match self.root() {
            Self::Unauthorized => StatusCode::UNAUTHORIZED,
            Self::InvalidHash | Self::Body(_) => StatusCode::BAD_REQUEST,
            Self::Conflict => StatusCode::CONFLICT,
            Self::PayloadTooLarge => StatusCode::PAYLOAD_TOO_LARGE,
            Self::NotFound => StatusCode::NOT_FOUND,
            Self::Overloaded | Self::Closing | Self::Stopped(_) => StatusCode::SERVICE_UNAVAILABLE,
            Self::Disk(_) | Self::Remote(_) | Self::Fill(_) => StatusCode::BAD_GATEWAY,
        }
    }

    pub(crate) fn root(&self) -> &Self {
        match self {
            Self::Fill(cause) => cause.root(),
            _ => self,
        }
    }

    pub(crate) fn is_io(&self) -> bool {
        match self.root() {
            Self::Disk(_) => true,
            Self::Remote(error) => matches!(error.kind(), ErrorKind::IOError),
            _ => false,
        }
    }

    pub(crate) fn is_local_corrupt(&self) -> bool {
        matches!(
            self.root(),
            Self::Disk(error)
                if matches!(
                    error.kind(),
                    io::ErrorKind::NotFound
                        | io::ErrorKind::InvalidData
                        | io::ErrorKind::UnexpectedEof
                )
        )
    }

    pub(crate) fn is_retryable(&self) -> bool {
        match self.root() {
            Self::Disk(_) => !self.is_local_corrupt(),
            Self::Remote(error) => match error.kind() {
                ErrorKind::InputInvalid
                | ErrorKind::ObjectNotDiscoverable
                | ErrorKind::OperationCancelled => false,
                ErrorKind::ServiceError => !matches!(
                    error.code(),
                    Some(
                        "AccessDenied"
                            | "BadRequest"
                            | "EntityTooLarge"
                            | "InvalidAccessKeyId"
                            | "InvalidArgument"
                            | "MalformedXML"
                            | "NoSuchBucket"
                            | "SignatureDoesNotMatch"
                    )
                ),
                _ => true,
            },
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
