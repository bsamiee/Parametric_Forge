use std::collections::HashMap;
use std::collections::hash_map::Entry;
use std::fs::File;
use std::io;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use axum::Router;
use axum::body::{Body, HttpBody};
use axum::extract::{Path, State};
use axum::http::{HeaderMap, HeaderValue, StatusCode, header};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use bytes::Bytes;
use futures_util::future::{FutureExt, RemoteHandle, Shared};
use futures_util::stream::{BoxStream, StreamExt, TryStreamExt};
use tokio::io::{AsyncWriteExt, BufWriter};
use tracing::Instrument;

use crate::auth::Authorizer;
use crate::disk::{DiskCache, Object};
use crate::error::CacheError;
use crate::hash::CacheHash;
use crate::remote::RemoteStore;
use crate::telemetry::{CacheTier, Operation, Outcome, Telemetry};
use crate::upload::UploadQueue;

// --- [CONSTANTS] -----------------------------------------------------------------------

pub(crate) const CACHE_ROUTE: &str = "/v1/cache/{hash}";

// --- [MODELS] --------------------------------------------------------------------------

type Fill = Shared<RemoteHandle<Result<Object, Arc<CacheError>>>>;

#[derive(Debug, Clone)]
pub(crate) struct AppState {
    pub(crate) auth: Authorizer,
    pub(crate) disk: Arc<DiskCache>,
    pub(crate) remote: Arc<RemoteStore>,
    pub(crate) uploads: UploadQueue,
    pub(crate) telemetry: Arc<Telemetry>,
    pub(crate) fills: Arc<Mutex<HashMap<CacheHash, Fill>>>,
    pub(crate) max_object_bytes: u64,
}

impl AppState {
    fn requested(&self, headers: &HeaderMap, hash: &str) -> Result<CacheHash, CacheError> {
        self.auth.authorize(headers)?;
        CacheHash::parse(hash)
    }

    // --- [READS]

    async fn read(
        &self,
        hash: &CacheHash,
    ) -> Result<(CacheTier, u64, BoxStream<'static, io::Result<Bytes>>), CacheError> {
        let stored = |tier, object: Object| {
            let size = object.size();
            (tier, size, self.disk.chunks(hash.clone(), object).boxed())
        };
        if let Some(object) = self.disk.open(hash).await {
            return Ok(stored(CacheTier::Disk, object));
        }
        match self.join_fill(hash).await {
            Ok(object) => Ok(stored(CacheTier::R2, object)),
            Err(cause) if cause.is_io() => {
                let (size, chunks) = self.remote.stream(hash).await?;
                Ok((CacheTier::R2, size, chunks.boxed()))
            }
            Err(cause) => Err(CacheError::Fill(cause)),
        }
    }

    fn join_fill(&self, hash: &CacheHash) -> Fill {
        match self.fills().entry(hash.clone()) {
            Entry::Occupied(running) => {
                self.telemetry.coalesced();
                running.get().clone()
            }
            Entry::Vacant(slot) => {
                let state = self.clone();
                let hash = hash.clone();
                let (task, fill) = async move {
                    let filled = state.fill(&hash).await;
                    state.fills().remove(&hash);
                    filled.map_err(Arc::new)
                }
                .remote_handle();
                tokio::spawn(task);
                slot.insert(fill.shared()).clone()
            }
        }
    }

    #[tracing::instrument(skip(self), fields(%hash))]
    async fn fill(&self, hash: &CacheHash) -> Result<Object, CacheError> {
        if let Some(object) = self.disk.open(hash).await {
            return Ok(object);
        }
        let mut transfer = self.telemetry.begin(Operation::Fill);
        let filled = async {
            let staged = self.disk.stage().await?;
            self.remote.download(hash, staged.try_clone()?).await?;
            self.disk.keep(hash, staged).await
        }
        .await;
        match &filled {
            Ok(object) => transfer.complete(Outcome::Stored, object.size()),
            Err(error) => transfer.fail(error),
        }
        filled
    }

    fn fills(&self) -> MutexGuard<'_, HashMap<CacheHash, Fill>> {
        self.fills.lock().unwrap_or_else(PoisonError::into_inner)
    }

    // --- [WRITES]

    async fn receive(&self, body: Body, received: &mut u64) -> Result<File, CacheError> {
        let staged = tokio::fs::File::from_std(self.disk.stage().await?);
        let mut writer = body
            .into_data_stream()
            .map(|chunk| {
                let chunk = chunk.map_err(CacheError::Body)?;
                *received += chunk.len() as u64;
                (*received <= self.max_object_bytes)
                    .then_some(chunk)
                    .ok_or(CacheError::PayloadTooLarge)
            })
            .try_fold(
                BufWriter::with_capacity(self.disk.buffer_bytes(), staged),
                |mut writer, chunk| async move {
                    writer.write_all(&chunk).await?;
                    Ok(writer)
                },
            )
            .await?;
        writer.flush().await?;
        Ok(writer.into_inner().into_std().await)
    }
}

// --- [COMPOSITION] ---------------------------------------------------------------------

pub(crate) fn router(state: AppState) -> Router {
    Router::new()
        .route(CACHE_ROUTE, get(get_artifact).put(put_artifact))
        .with_state(state)
}

// --- [OPERATIONS] ----------------------------------------------------------------------

#[tracing::instrument(skip_all, fields(hash))]
async fn get_artifact(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(hash): Path<String>,
) -> Result<Response, CacheError> {
    let mut transfer = state.telemetry.begin(Operation::Get);
    let (tier, size, chunks) = async {
        let hash = state.requested(&headers, &hash)?;
        state.read(&hash).await
    }
    .await
    .inspect_err(|error| transfer.fail(error))?;

    transfer.respond(tier);
    let body = chunks.inspect(move |chunk| transfer.deliver(chunk, size));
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
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(hash): Path<String>,
    body: Body,
) -> Result<StatusCode, CacheError> {
    let mut transfer = state.telemetry.begin(Operation::Put);
    let stored = async {
        let hash = state.requested(&headers, &hash)?;
        if body.size_hint().lower() > state.max_object_bytes {
            return Err(CacheError::PayloadTooLarge);
        }
        let reservation = state.disk.reserve(&hash).await?;
        let received = Arc::new(state.receive(body, &mut transfer.bytes).await?);
        let size = transfer.bytes;
        let uploads = state.uploads.clone();
        tokio::spawn(
            async move {
                let object = reservation.commit(received, false).await?;
                uploads.enqueue(object, size);
                Ok(size)
            }
            .in_current_span(),
        )
        .await?
    }
    .await;
    match stored {
        Ok(size) => {
            transfer.complete(Outcome::Stored, size);
            Ok(StatusCode::OK)
        }
        Err(error) => {
            transfer.fail(&error);
            Err(error)
        }
    }
}
