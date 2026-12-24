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
use futures_util::future::{self, BoxFuture, FutureExt, Shared, TryFutureExt};
use futures_util::stream::{BoxStream, StreamExt, TryStreamExt};
use rustix::process::{self, Resource};
use sha2::{Digest, Sha256};
use subtle::ConstantTimeEq;
use tokio::io::{AsyncWriteExt, BufWriter};
use tokio::sync::{OwnedSemaphorePermit, Semaphore};
use tokio_util::sync::CancellationToken;
use tokio_util::task::TaskTracker;
use tracing::Instrument;

use crate::disk::{BUFFER_BYTES, DiskCache, Object, Reservation};
use crate::error::CacheError;
use crate::hash::CacheHash;
use crate::remote::RemoteStore;
use crate::telemetry::{CacheTier, Operation, Outcome, Telemetry};
use crate::upload::Upload;

// --- [CONSTANTS] -----------------------------------------------------------------------

pub(crate) const CACHE_ROUTE: &str = "/v1/cache/{hash}";
const UPLOAD_CONCURRENCY: usize = 16;

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone)]
struct Fill(Shared<BoxFuture<'static, Result<Object, Arc<CacheError>>>>);

// --- [SERVICES] ------------------------------------------------------------------------

#[derive(Debug)]
pub(crate) struct AppState {
    token: [u8; 32],
    disk: Arc<DiskCache>,
    remote: Arc<RemoteStore>,
    telemetry: Arc<Telemetry>,
    fills: Mutex<HashMap<CacheHash, Fill>>,
    bodies: Arc<Semaphore>,
    uploads: Semaphore,
    tasks: TaskTracker,
    closing: CancellationToken,
}

impl AppState {
    pub(crate) fn new(
        token: &str,
        disk: Arc<DiskCache>,
        remote: Arc<RemoteStore>,
        telemetry: Arc<Telemetry>,
    ) -> Self {
        let files = process::getrlimit(Resource::Nofile)
            .current
            .map_or(u64::MAX, |limit| limit.saturating_sub(128) / 2);
        let buffers = remote.buffer_bytes() / 4 / BUFFER_BYTES as u64;
        let bodies = usize::try_from(files.min(buffers)).map_or(Semaphore::MAX_PERMITS, |bodies| {
            bodies.clamp(16, Semaphore::MAX_PERMITS)
        });
        Self {
            token: Sha256::digest(token).into(),
            disk,
            remote,
            telemetry,
            fills: Mutex::default(),
            bodies: Arc::new(Semaphore::new(bodies)),
            uploads: Semaphore::new(UPLOAD_CONCURRENCY),
            tasks: TaskTracker::new(),
            closing: CancellationToken::new(),
        }
    }

    pub(crate) async fn close(&self) {
        self.closing.cancel();
        self.tasks.close();
        self.tasks.wait().await;
    }

    fn requested(&self, headers: &HeaderMap, hash: &str) -> Result<CacheHash, CacheError> {
        headers
            .get(header::AUTHORIZATION)
            .and_then(|value| value.to_str().ok())
            .and_then(|value| value.strip_prefix("Bearer "))
            .filter(|token| bool::from(Sha256::digest(token).as_slice().ct_eq(&self.token)))
            .ok_or(CacheError::Unauthorized)
            .and_then(|_| CacheHash::parse(hash))
    }

    fn acquire_body(&self) -> Result<OwnedSemaphorePermit, CacheError> {
        Arc::clone(&self.bodies)
            .try_acquire_owned()
            .map_err(|_| CacheError::Overloaded)
    }

    // --- [READS]

    async fn read(
        self: &Arc<Self>,
        hash: &CacheHash,
    ) -> Result<
        (
            OwnedSemaphorePermit,
            CacheTier,
            u64,
            BoxStream<'static, io::Result<Bytes>>,
        ),
        CacheError,
    > {
        let stored = |permit, object: Object| {
            let (tier, size) = (object.tier(), object.size());
            let chunks = self.disk.chunks(hash.clone(), object).boxed();
            (permit, tier, size, chunks)
        };
        let opened = self.disk.open(hash, || self.acquire_body()).await?;
        if let Some((permit, object)) = opened {
            Ok(stored(permit, object))
        } else {
            match self.fill(hash).await {
                Ok(object) => Ok(stored(self.acquire_body()?, object)),
                Err(error) if error.is_io() => {
                    let permit = self.acquire_body()?;
                    let (size, chunks) = self.remote.stream(hash).await?;
                    Ok((permit, CacheTier::R2, size, chunks.boxed()))
                }
                Err(error) => Err(error),
            }
        }
    }

    async fn fill(self: &Arc<Self>, hash: &CacheHash) -> Result<Object, CacheError> {
        let running = match self.fills().entry(hash.clone()) {
            Entry::Occupied(running) => {
                self.telemetry.coalesced();
                running.get().clone()
            }
            Entry::Vacant(slot) => {
                self.remote
                    .may_hold(hash)
                    .then_some(())
                    .ok_or(CacheError::NotFound)?;
                let permit = self.acquire_body()?;
                let state = Arc::clone(self);
                let hash = hash.clone();
                let task = self.tasks.spawn(async move {
                    let filled = state
                        .closing
                        .run_until_cancelled(state.download(&hash))
                        .await
                        .unwrap_or(Err(CacheError::Closing));
                    drop(permit);
                    state.fills().remove(&hash);
                    filled
                });
                let filled = task
                    .map_err(CacheError::Stopped)
                    .and_then(future::ready)
                    .map_err(Arc::new);
                slot.insert(Fill(filled.boxed().shared())).clone()
            }
        };
        running.0.await.map_err(CacheError::Fill)
    }

    #[tracing::instrument(skip(self), fields(%hash))]
    async fn download(&self, hash: &CacheHash) -> Result<Object, CacheError> {
        if let Some(((), object)) = self.disk.open(hash, || Ok(())).await? {
            Ok(object)
        } else {
            let mut transfer = self.telemetry.begin(Operation::Fill);
            let filled = async {
                let staged = self.disk.stage().await?;
                self.remote.download(hash, staged.try_clone()?).await?;
                self.disk.keep(hash, staged).await
            }
            .await;
            transfer.settle(
                filled
                    .as_ref()
                    .map(|object| (Outcome::Stored, object.size())),
            );
            filled
        }
    }

    fn fills(&self) -> MutexGuard<'_, HashMap<CacheHash, Fill>> {
        self.fills.lock().unwrap_or_else(PoisonError::into_inner)
    }

    // --- [WRITES]

    pub(crate) fn upload(self: &Arc<Self>, object: Reservation, size: u64, digest: Option<String>) {
        let state = Arc::clone(self);
        let upload = Upload {
            object,
            size,
            digest,
            transfer: self.telemetry.begin(Operation::Upload),
        };
        _ = self.tasks.spawn(async move {
            let _permit = state.uploads.acquire().await;
            upload.run(&state.remote, &state.closing).await;
        });
    }

    async fn receive(
        &self,
        body: Body,
        reservation: &Reservation,
        received: &mut u64,
    ) -> Result<(File, String), CacheError> {
        let claimed = body.size_hint().lower();
        reservation.claim(claimed)?;
        let _permit = self.acquire_body()?;
        let staged = tokio::fs::File::from_std(self.disk.stage().await?);
        let (mut writer, hasher) = body
            .into_data_stream()
            .map_err(CacheError::Body)
            .try_fold(
                (
                    BufWriter::with_capacity(BUFFER_BYTES, staged),
                    Sha256::new(),
                ),
                |(mut writer, hasher), chunk| {
                    *received += chunk.len() as u64;
                    let claim = (*received > claimed)
                        .then(|| reservation.claim(*received))
                        .transpose();
                    async move {
                        claim?;
                        writer.write_all(&chunk).await?;
                        Ok((writer, hasher.chain_update(&chunk)))
                    }
                },
            )
            .await?;
        writer.flush().await?;
        Ok((
            writer.into_inner().into_std().await,
            hex::encode(hasher.finalize()),
        ))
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
    headers: HeaderMap,
    Path(hash): Path<String>,
) -> Result<Response, CacheError> {
    let mut transfer = state.telemetry.begin(Operation::Get);
    let (permit, tier, size, chunks) = async {
        let hash = state.requested(&headers, &hash)?;
        state.read(&hash).await
    }
    .await
    .inspect_err(|error| transfer.settle(Err(error)))?;

    transfer.respond(tier, size);
    let body = chunks.inspect(move |chunk| {
        let _keep = &permit;
        transfer.deliver(chunk, size);
    });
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
    let stored = async {
        let hash = state.requested(&headers, &hash)?;
        let reservation = state.disk.reserve(&hash).await?;
        let (received, digest) = state
            .receive(body, &reservation, &mut transfer.bytes)
            .await?;
        let size = transfer.bytes;
        let uploads = Arc::clone(&state);
        let committed = async move {
            let object = reservation.commit(Arc::new(received), false).await?;
            uploads.upload(object, size, Some(digest));
            Ok((Outcome::Stored, size))
        };
        state.tasks.spawn(committed.in_current_span()).await?
    }
    .await;
    transfer.settle(stored.as_ref().copied());
    stored.map(|_| StatusCode::OK)
}
