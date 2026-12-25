use std::io::{self, ErrorKind};
use std::sync::Arc;

use axum::Router;
use axum::body::{Body, HttpBody};
use axum::extract::{MatchedPath, Path, State};
use axum::http::{HeaderMap, HeaderValue, StatusCode, header};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use blake3::Hash;
use bytes::Bytes;
use futures_util::stream::{self, StreamExt, TryStreamExt};
use headers::authorization::{Basic, Bearer};
use headers::{Authorization, HeaderMapExt};
use tokio::fs::File;
use tokio::task;
use tokio_util::io::{ReaderStream, StreamReader, SyncIoBridge};

use crate::error::CacheError;
use crate::store::{GZIP_HEADER, Key, Store, Stored};
use crate::telemetry::{Operation, Outcome, Telemetry};

// --- [CONSTANTS] -----------------------------------------------------------------------

pub(crate) const BUFFER_BYTES: usize = 512 << 10;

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

    fn authorize(&self, headers: &HeaderMap) -> Result<(), CacheError> {
        headers
            .get(header::AUTHORIZATION)
            .ok_or(CacheError::Anonymous)?;
        headers
            .typed_get::<Authorization<Bearer>>()
            .map(|bearer| blake3::hash(bearer.token().as_bytes()))
            .or_else(|| {
                let basic = headers.typed_get::<Authorization<Basic>>()?;
                Some(blake3::hash(basic.password().as_bytes()))
            })
            .filter(|token| *token == self.token)
            .map(drop)
            .ok_or(CacheError::Unauthorized)
    }
}

// --- [COMPOSITION] ---------------------------------------------------------------------

pub(crate) fn router(state: Arc<AppState>) -> Router {
    let entry = |key: fn(String) -> Result<Key, CacheError>| {
        get(
            move |State(state): State<Arc<AppState>>,
                  route: MatchedPath,
                  Path(raw): Path<String>| { read(state, route, key(raw)) },
        )
        .put(
            move |State(state): State<Arc<AppState>>,
                  route: MatchedPath,
                  headers: HeaderMap,
                  Path(raw): Path<String>,
                  body: Body| write(state, route, headers, key(raw), body),
        )
    };
    Router::new()
        .route("/v1/cache/{hash}", entry(Key::result))
        .route("/stats", get(async || "{}"))
        .route("/{*path}", entry(Key::file))
        .with_state(state)
}

// --- [OPERATIONS] ----------------------------------------------------------------------

async fn read(
    state: Arc<AppState>,
    route: MatchedPath,
    key: Result<Key, CacheError>,
) -> Result<Response, CacheError> {
    let mut transfer = state.telemetry.begin(Operation::Get, route);
    let stored = async {
        let key = key?;
        transfer.namespace(state.store.namespace(&key));
        let store = Arc::clone(&state.store);
        task::spawn_blocking(move || store.read(&key)).await?
    }
    .await
    .inspect_err(|error| transfer.settle(Err(error)))?;

    let (size, content) = match stored {
        Stored::Result(parts) => (
            GZIP_HEADER.len() as u64 + parts.iter().map(|(_, bytes)| bytes).sum::<u64>(),
            stream::once(async { Ok(Bytes::from_static(&GZIP_HEADER)) })
                .chain(
                    stream::iter(parts)
                        .then(|(path, _)| File::open(path))
                        .map_ok(|part| ReaderStream::with_capacity(part, BUFFER_BYTES))
                        .try_flatten(),
                )
                .left_stream(),
        ),
        Stored::File(file, size) => (
            size,
            ReaderStream::with_capacity(File::from_std(file), BUFFER_BYTES).right_stream(),
        ),
    };
    transfer.respond();
    let body = content.inspect(move |chunk| transfer.deliver(chunk, size));
    let headers = [
        (
            header::CONTENT_TYPE,
            HeaderValue::from_static("application/octet-stream"),
        ),
        (header::CONTENT_LENGTH, HeaderValue::from(size)),
    ];
    Ok((headers, Body::from_stream(body)).into_response())
}

async fn write(
    state: Arc<AppState>,
    route: MatchedPath,
    headers: HeaderMap,
    key: Result<Key, CacheError>,
    body: Body,
) -> Result<StatusCode, CacheError> {
    let mut transfer = state.telemetry.begin(Operation::Put, route);
    let size = body.size_hint().lower();
    let stored = async {
        let received = body
            .into_data_stream()
            .map_err(|error| io::Error::new(ErrorKind::ConnectionAborted, error));
        match state.authorize(&headers).and(key) {
            Ok(key) => {
                transfer.namespace(state.store.namespace(&key));
                let store = Arc::clone(&state.store);
                let upload = SyncIoBridge::new(StreamReader::new(received));
                task::spawn_blocking(move || store.write(&key, upload)).await?
            }
            Err(error) => {
                received.try_for_each(async |_| Ok(())).await?;
                Err(error)
            }
        }
    }
    .await;
    transfer.settle(stored.as_ref().map(|()| (Outcome::Stored, size)));
    stored.map(|()| StatusCode::OK)
}
