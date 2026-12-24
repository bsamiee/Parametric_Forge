use std::collections::HashMap;
use std::collections::hash_map::Entry;
use std::fs::File;
use std::io;
use std::sync::{Arc, Mutex, PoisonError};

use axum::Router;
use axum::body::{Body, HttpBody};
use axum::extract::{Path, State};
use axum::http::{HeaderMap, HeaderValue, StatusCode, header};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use bytes::Bytes;
use futures_util::future::{FutureExt, Shared};
use futures_util::stream::{BoxStream, StreamExt, TryStreamExt};
use sha2::{Digest, Sha256};
use tokio::io::{AsyncWriteExt, BufWriter};
use tokio::sync::{OwnedSemaphorePermit, Semaphore, oneshot, watch};
use tokio_util::task::TaskTracker;
use tracing::Instrument;

use crate::Shutdown;
use crate::auth::Authorizer;
use crate::disk::{BUFFER_BYTES, DiskCache, Object, Reservation};
use crate::error::CacheError;
use crate::hash::{CacheHash, ContentDigest};
use crate::remote::{Origin, RemoteStore};
use crate::telemetry::{CacheTier, Operation, Outcome, Telemetry};
use crate::upload::UploadQueue;

// --- [CONSTANTS] -----------------------------------------------------------------------

pub(crate) const CACHE_ROUTE: &str = "/v1/cache/{hash}";

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone)]
enum FillOutcome {
    Ready(CacheTier, Object),
    Failed(Arc<CacheError>),
}

#[derive(Debug, Clone)]
struct Fill(Shared<oneshot::Receiver<FillOutcome>>);

impl Fill {
    async fn wait(self) -> FillOutcome {
        self.0
            .await
            .unwrap_or_else(|_| FillOutcome::Failed(Arc::new(CacheError::Closing)))
    }
}

struct FillGuard {
    fills: Arc<Mutex<HashMap<CacheHash, Fill>>>,
    hash: CacheHash,
}

impl Drop for FillGuard {
    fn drop(&mut self) {
        self.fills
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .remove(&self.hash);
    }
}

#[derive(Debug, Clone)]
pub(crate) struct AppState {
    auth: Authorizer,
    disk: Arc<DiskCache>,
    remote: Arc<RemoteStore>,
    uploads: UploadQueue,
    telemetry: Arc<Telemetry>,
    fills: Arc<Mutex<HashMap<CacheHash, Fill>>>,
    bodies: Arc<Semaphore>,
    tasks: TaskTracker,
    shutdown: watch::Receiver<Shutdown>,
}

impl AppState {
    pub(crate) fn new(
        auth: Authorizer,
        disk: Arc<DiskCache>,
        remote: Arc<RemoteStore>,
        uploads: UploadQueue,
        telemetry: Arc<Telemetry>,
        tasks: TaskTracker,
        shutdown: watch::Receiver<Shutdown>,
    ) -> Self {
        Self {
            auth,
            disk,
            remote,
            uploads,
            telemetry,
            fills: Arc::default(),
            bodies: Arc::new(Semaphore::new(DiskCache::body_limit())),
            tasks,
            shutdown,
        }
    }

    fn requested(&self, headers: &HeaderMap, hash: &str) -> Result<CacheHash, CacheError> {
        self.auth.authorize(headers)?;
        CacheHash::parse(hash)
    }

    fn acquire_body(&self) -> Result<OwnedSemaphorePermit, CacheError> {
        Arc::clone(&self.bodies)
            .try_acquire_owned()
            .map_err(|_| CacheError::Overloaded)
    }

    // --- [READS]

    async fn read(
        &self,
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
        let stored = |permit, tier, object: Object| {
            (
                permit,
                tier,
                object.size(),
                self.disk.chunks(hash.clone(), object).boxed(),
            )
        };
        let opened = self.disk.open(hash, || self.acquire_body()).await?;
        if let Some((permit, object)) = opened {
            Ok(stored(permit, CacheTier::Disk, object))
        } else {
            match self.join_fill(hash)?.wait().await {
                FillOutcome::Ready(tier, object) => Ok(stored(self.acquire_body()?, tier, object)),
                FillOutcome::Failed(cause) if cause.is_io() => {
                    let permit = self.acquire_body()?;
                    let (size, chunks) = self.remote.stream(hash).await?;
                    Ok((permit, CacheTier::R2, size, chunks.boxed()))
                }
                FillOutcome::Failed(cause) => Err(CacheError::Fill(cause)),
            }
        }
    }

    fn join_fill(&self, hash: &CacheHash) -> Result<Fill, CacheError> {
        let mut fills = self.fills.lock().unwrap_or_else(PoisonError::into_inner);
        match fills.entry(hash.clone()) {
            Entry::Occupied(running) => {
                self.telemetry.coalesced();
                Ok(running.get().clone())
            }
            Entry::Vacant(slot) => {
                self.remote
                    .may_hold(hash)
                    .then_some(())
                    .ok_or(CacheError::NotFound)?;
                let permit = self.acquire_body()?;
                let (done, wait) = oneshot::channel();
                let disk = Arc::clone(&self.disk);
                let remote = Arc::clone(&self.remote);
                let telemetry = Arc::clone(&self.telemetry);
                let fills = Arc::clone(&self.fills);
                let shutdown = self.shutdown.clone();
                let hash = hash.clone();
                _ = self.tasks.spawn(async move {
                    let guard = FillGuard {
                        fills,
                        hash: hash.clone(),
                    };
                    let outcome =
                        match fill_artifact(disk, remote, telemetry, &hash, shutdown).await {
                            Ok((tier, object)) => FillOutcome::Ready(tier, object),
                            Err(error) => FillOutcome::Failed(Arc::new(error)),
                        };
                    drop(permit);
                    drop(guard);
                    _ = done.send(outcome);
                });
                Ok(slot.insert(Fill(wait.shared())).clone())
            }
        }
    }

    // --- [WRITES]

    async fn receive(
        &self,
        body: Body,
        reservation: &Reservation,
        received: &mut u64,
    ) -> Result<(File, ContentDigest), CacheError> {
        let limits = self.disk.write_limits(reservation);
        let capacity = body
            .size_hint()
            .upper()
            .and_then(|max| usize::try_from(max).ok())
            .map_or(BUFFER_BYTES, |max| max.min(BUFFER_BYTES));
        let staged = tokio::fs::File::from_std(self.disk.stage().await?);
        let (mut writer, hasher) = body
            .into_data_stream()
            .map(|chunk| {
                let chunk = chunk.map_err(CacheError::Body)?;
                *received += chunk.len() as u64;
                match *received {
                    total if total > limits.object => Err(CacheError::PayloadTooLarge),
                    total if total > limits.dirty => Err(CacheError::Overloaded),
                    _ => Ok(chunk),
                }
            })
            .try_fold(
                (BufWriter::with_capacity(capacity, staged), Sha256::new()),
                |(mut writer, mut hasher), chunk| async move {
                    hasher.update(&chunk);
                    writer.write_all(&chunk).await?;
                    Ok((writer, hasher))
                },
            )
            .await?;
        writer.flush().await?;
        Ok((
            writer.into_inner().into_std().await,
            ContentDigest::from(<[u8; 32]>::from(hasher.finalize())),
        ))
    }
}

// --- [COMPOSITION] ---------------------------------------------------------------------

pub(crate) fn router(state: AppState) -> Router {
    Router::new()
        .route(CACHE_ROUTE, get(get_artifact).put(put_artifact))
        .with_state(state)
}

// --- [OPERATIONS] ----------------------------------------------------------------------

#[tracing::instrument(skip(disk, remote, telemetry, shutdown), fields(%hash))]
async fn fill_artifact(
    disk: Arc<DiskCache>,
    remote: Arc<RemoteStore>,
    telemetry: Arc<Telemetry>,
    hash: &CacheHash,
    mut shutdown: watch::Receiver<Shutdown>,
) -> Result<(CacheTier, Object), CacheError> {
    if let Some(((), object)) = disk.open(hash, || Ok(())).await? {
        Ok((CacheTier::Disk, object))
    } else {
        let mut transfer = telemetry.begin(Operation::Fill);
        let filled = async {
            let staged = disk.stage().await?;
            remote
                .download(hash, staged.try_clone()?, &mut shutdown)
                .await?;
            disk.keep(hash, staged).await
        }
        .await;
        match &filled {
            Ok(object) => transfer.complete(Outcome::Stored, object.size()),
            Err(error) => transfer.fail(error),
        }
        filled.map(|object| (CacheTier::R2, object))
    }
}

#[tracing::instrument(skip_all, fields(hash))]
async fn get_artifact(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(hash): Path<String>,
) -> Result<Response, CacheError> {
    let mut transfer = state.telemetry.begin(Operation::Get);
    let (permit, tier, size, chunks) = async {
        let hash = state.requested(&headers, &hash)?;
        state.read(&hash).await
    }
    .await
    .inspect_err(|error| transfer.fail(error))?;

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
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(hash): Path<String>,
    body: Body,
) -> Result<StatusCode, CacheError> {
    let mut transfer = state.telemetry.begin(Operation::Put);
    let stored = async {
        let hash = state.requested(&headers, &hash)?;
        let reservation = state
            .disk
            .reserve(&hash, Some(body.size_hint().lower()))
            .await?;
        let permit = state.acquire_body()?;
        let (received, digest) = state
            .receive(body, &reservation, &mut transfer.bytes)
            .await?;
        drop(permit);
        let size = transfer.bytes;
        let received = Arc::new(received);
        let uploads = state.uploads.clone();
        state
            .tasks
            .spawn(
                async move {
                    let object = reservation.commit(received, false).await?;
                    uploads.enqueue(object, size, Origin::Accepted(digest))?;
                    Ok::<_, CacheError>(size)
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
