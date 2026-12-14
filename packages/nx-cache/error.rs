use std::io;
use std::net::SocketAddr;
use std::path::PathBuf;

use axum::http::{StatusCode, header};
use axum::response::{IntoResponse, Response};
use thiserror::Error;

// --- [ERRORS] --------------------------------------------------------------------------

#[derive(Debug, Error)]
pub(crate) enum CacheError {
    #[error("invalid configuration for {field}: {detail}")]
    Config {
        field: &'static str,
        detail: &'static str,
    },
    #[error("unauthorized request")]
    Unauthorized,
    #[error("forbidden request")]
    Forbidden,
    #[error("invalid cache hash")]
    InvalidHash,
    #[error("unsupported expectation")]
    ExpectationFailed,
    #[error("artifact already exists")]
    Conflict,
    #[error("artifact not found")]
    NotFound,
    #[error("invalid request body: {0}")]
    Body(axum::Error),
    #[error("failed to bind listener on {addr}: {source}")]
    Bind { addr: SocketAddr, source: io::Error },
    #[error("disk operation failed at {path}: {source}")]
    Disk { path: PathBuf, source: io::Error },
    #[error("remote object storage failed during {operation}: {detail}")]
    Remote {
        operation: &'static str,
        detail: String,
    },
}

impl IntoResponse for CacheError {
    fn into_response(self) -> Response {
        match self {
            Self::Unauthorized => (
                StatusCode::UNAUTHORIZED,
                [(header::CONNECTION, "close")],
                "unauthorized",
            )
                .into_response(),
            Self::Forbidden => (
                StatusCode::FORBIDDEN,
                [(header::CONNECTION, "close")],
                "forbidden",
            )
                .into_response(),
            Self::InvalidHash => (
                StatusCode::BAD_REQUEST,
                [(header::CONNECTION, "close")],
                "invalid hash",
            )
                .into_response(),
            Self::ExpectationFailed => (
                StatusCode::EXPECTATION_FAILED,
                [(header::CONNECTION, "close")],
                "expectation failed",
            )
                .into_response(),
            Self::Conflict => (
                StatusCode::CONFLICT,
                [(header::CONNECTION, "close")],
                "artifact already exists",
            )
                .into_response(),
            Self::NotFound => (StatusCode::NOT_FOUND, "artifact not found").into_response(),
            Self::Body(_) => (
                StatusCode::BAD_REQUEST,
                [(header::CONNECTION, "close")],
                "invalid request body",
            )
                .into_response(),
            Self::Disk { .. } | Self::Remote { .. } => {
                tracing::error!(error = %self, "request failed");
                (StatusCode::BAD_GATEWAY, "storage error").into_response()
            }
            Self::Config { .. } | Self::Bind { .. } => {
                tracing::error!(error = %self, "server error");
                (StatusCode::INTERNAL_SERVER_ERROR, "internal error").into_response()
            }
        }
    }
}
