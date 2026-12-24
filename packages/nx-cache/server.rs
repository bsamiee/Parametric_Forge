use std::io::{self, ErrorKind};
use std::sync::Arc;

use axum::Router;
use axum::body::{Body, HttpBody};
use axum::extract::{Path, State};
use axum::http::{HeaderMap, HeaderValue, StatusCode, header};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use blake3::Hash;
use bytes::Bytes;
use futures_util::stream::{self, StreamExt, TryStreamExt};
use tokio::fs::File;
use tokio::task;
use tokio_util::io::{ReaderStream, StreamReader, SyncIoBridge};

use crate::error::CacheError;
use crate::store::{CacheHash, GZIP_HEADER, Store};
use crate::telemetry::{Operation, Outcome, Telemetry};

// --- [CONSTANTS] -----------------------------------------------------------------------

pub(crate) const BUFFER_BYTES: usize = 512 << 10;
pub(crate) const CACHE_ROUTE: &str = "/v1/cache/{hash}";

// --- [SERVICES] ------------------------------------------------------------------------

#[derive(Debug)]
pub(crate) struct AppState {
    token: Hash,
    store: Arc<Store>,
    telemetry: Arc<Telemetry>,
}

impl AppState {
    pub(crate) fn new(token: &str, store: Arc<Store>, telemetry: Arc<Telemetry>) -> Self {
        Self {
            token: blake3::hash(token.as_bytes()),
            store,
            telemetry,
        }
    }

    fn writer(&self, headers: &HeaderMap) -> Result<(), CacheError> {
        headers
            .get(header::AUTHORIZATION)
            .ok_or(CacheError::Anonymous)?
            .to_str()
            .ok()
            .and_then(|value| value.strip_prefix("Bearer "))
            .filter(|token| blake3::hash(token.as_bytes()) == self.token)
            .map(drop)
            .ok_or(CacheError::Unauthorized)
    }
}

// --- [COMPOSITION] ---------------------------------------------------------------------

pub(crate) fn router(state: Arc<AppState>) -> Router {
    Router::new()
        .route(CACHE_ROUTE, get(get_artifact).put(put_artifact))
        .with_state(state)
}

// --- [OPERATIONS] ----------------------------------------------------------------------

#[tracing::instrument(skip_all, fields(hash))]
async fn get_artifact(
    State(state): State<Arc<AppState>>,
    Path(hash): Path<String>,
) -> Result<Response, CacheError> {
    let mut transfer = state.telemetry.begin(Operation::Get);
    let parts = async {
        let hash = CacheHash::parse(hash)?;
        let store = Arc::clone(&state.store);
        task::spawn_blocking(move || store.read(&hash)).await?
    }
    .await
    .inspect_err(|error| transfer.settle(Err(error)))?;

    let size = GZIP_HEADER.len() as u64 + parts.iter().map(|(_, bytes)| bytes).sum::<u64>();
    transfer.respond();
    let content = stream::iter(parts)
        .then(|(path, _)| File::open(path))
        .map_ok(|part| ReaderStream::with_capacity(part, BUFFER_BYTES))
        .try_flatten();
    let body = stream::once(async { Ok(Bytes::from_static(&GZIP_HEADER)) })
        .chain(content)
        .inspect(move |chunk| transfer.deliver(chunk, size));
    let headers = [
        (
            header::CONTENT_TYPE,
            HeaderValue::from_static("application/octet-stream"),
        ),
        (header::CONTENT_LENGTH, HeaderValue::from(size)),
    ];
    Ok((headers, Body::from_stream(body)).into_response())
}

#[tracing::instrument(skip_all, fields(hash))]
async fn put_artifact(
    State(state): State<Arc<AppState>>,
    headers: HeaderMap,
    Path(hash): Path<String>,
    body: Body,
) -> Result<StatusCode, CacheError> {
    let mut transfer = state.telemetry.begin(Operation::Put);
    let size = body.size_hint().lower();
    let stored = async {
        let received = body
            .into_data_stream()
            .map_err(|error| io::Error::new(ErrorKind::ConnectionAborted, error));
        match state.writer(&headers) {
            Ok(()) => {
                let hash = CacheHash::parse(hash)?;
                let store = Arc::clone(&state.store);
                let archive = SyncIoBridge::new(StreamReader::new(received));
                task::spawn_blocking(move || store.write(&hash, archive)).await?
            }
            refused => received
                .try_for_each(async |_| Ok(()))
                .await
                .map_err(CacheError::from)
                .and(refused),
        }
    }
    .await;
    transfer.settle(stored.as_ref().map(|()| (Outcome::Stored, size)));
    stored.map(|()| StatusCode::OK)
}
