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
use sha2::{Digest, Sha256};
use tokio::io::{AsyncWriteExt, BufWriter};
use tokio::sync::{OwnedSemaphorePermit, Semaphore, mpsc};
use tokio::task::JoinHandle;
use tracing::Instrument;

use crate::auth::Authorizer;
use crate::disk::{BUFFER_BYTES, DiskCache, Object, Reservation};
use crate::error::CacheError;
use crate::hash::{CacheHash, ContentDigest};
use crate::remote::RemoteStore;
use crate::telemetry::{CacheTier, Operation, Outcome, Telemetry};
use crate::upload::UploadQueue;

// --- [CONSTANTS] -----------------------------------------------------------------------

pub(crate) const CACHE_ROUTE: &str = "/v1/cache/{hash}";

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone)]
pub(crate) struct Tasks(mpsc::UnboundedSender<()>);

impl Tasks {
    pub(crate) fn new() -> (Self, mpsc::UnboundedReceiver<()>) {
        let (sender, receiver) = mpsc::unbounded_channel();
        (Self(sender), receiver)
    }

    pub(crate) fn spawn<F>(&self, future: F) -> JoinHandle<F::Output>
    where
        F: Future + Send + 'static,
        F::Output: Send + 'static,
    {
        let guard = self.0.clone();
        tokio::spawn(async move {
            let output = future.await;
            drop(guard);
            output
        })
    }
}

#[derive(Debug, Clone)]
struct Filled {
    tier: CacheTier,
    object: Object,
}

#[derive(Debug, Clone)]
struct Fill(Shared<RemoteHandle<Result<Filled, Arc<CacheError>>>>);

impl Fill {
    async fn wait(self) -> Result<Filled, Arc<CacheError>> {
        self.0.await
    }
}

#[derive(Debug, Default)]
struct Fills(Mutex<HashMap<CacheHash, Fill>>);

impl Fills {
    fn lock(&self) -> MutexGuard<'_, HashMap<CacheHash, Fill>> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

struct FillGuard {
    fills: Arc<Fills>,
    hash: CacheHash,
}

impl Drop for FillGuard {
    fn drop(&mut self) {
        self.fills.lock().remove(&self.hash);
    }
}

#[derive(Debug, Clone)]
pub(crate) struct AppState {
    auth: Authorizer,
    disk: Arc<DiskCache>,
    remote: Arc<RemoteStore>,
    uploads: UploadQueue,
    telemetry: Arc<Telemetry>,
    fills: Arc<Fills>,
    bodies: Arc<Semaphore>,
    tasks: Tasks,
}

impl AppState {
    pub(crate) fn new(
        auth: Authorizer,
        disk: Arc<DiskCache>,
        remote: Arc<RemoteStore>,
        uploads: UploadQueue,
        telemetry: Arc<Telemetry>,
        tasks: Tasks,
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
    ) -> Result<(CacheTier, u64, BoxStream<'static, io::Result<Bytes>>), CacheError> {
        let stored = |tier, object: Object| {
            let size = object.size();
            (tier, size, self.disk.chunks(hash.clone(), object).boxed())
        };
        if let Some(object) = self.disk.open(hash).await {
            Ok(stored(CacheTier::Disk, object))
        } else {
            match self.join_fill(hash)?.wait().await {
                Ok(Filled { tier, object }) => Ok(stored(tier, object)),
                Err(cause) if cause.is_io() => {
                    let (size, chunks) = self.remote.stream(hash).await?;
                    Ok((CacheTier::R2, size, chunks.boxed()))
                }
                Err(cause) => Err(CacheError::Fill(cause)),
            }
        }
    }

    fn join_fill(&self, hash: &CacheHash) -> Result<Fill, CacheError> {
        match self.fills.lock().entry(hash.clone()) {
            Entry::Occupied(running) => {
                self.telemetry.coalesced();
                Ok(running.get().clone())
            }
            Entry::Vacant(slot) => {
                self.remote
                    .may_hold(hash)
                    .then_some(())
                    .ok_or(CacheError::NotFound)?;
                let disk = Arc::clone(&self.disk);
                let remote = Arc::clone(&self.remote);
                let telemetry = Arc::clone(&self.telemetry);
                let fills = Arc::clone(&self.fills);
                let hash = hash.clone();
                let (task, fill) = async move {
                    let _guard = FillGuard {
                        fills,
                        hash: hash.clone(),
                    };
                    fill_artifact(disk, remote, telemetry, &hash)
                        .await
                        .map_err(Arc::new)
                }
                .remote_handle();
                _ = self.tasks.spawn(task);
                Ok(slot.insert(Fill(fill.shared())).clone())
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
                (
                    BufWriter::with_capacity(BUFFER_BYTES, staged),
                    Sha256::new(),
                ),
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

#[tracing::instrument(skip(disk, remote, telemetry), fields(%hash))]
async fn fill_artifact(
    disk: Arc<DiskCache>,
    remote: Arc<RemoteStore>,
    telemetry: Arc<Telemetry>,
    hash: &CacheHash,
) -> Result<Filled, CacheError> {
    if let Some(object) = disk.open(hash).await {
        Ok(Filled {
            tier: CacheTier::Disk,
            object,
        })
    } else {
        let mut transfer = telemetry.begin(Operation::Fill);
        let filled = async {
            let staged = disk.stage().await?;
            remote.download(hash, staged.try_clone()?).await?;
            disk.keep(hash, staged).await
        }
        .await;
        match &filled {
            Ok(object) => transfer.complete(Outcome::Stored, object.size()),
            Err(error) => transfer.fail(error),
        }
        filled.map(|object| Filled {
            tier: CacheTier::R2,
            object,
        })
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
        let permit = state.acquire_body()?;
        let (tier, size, chunks) = state.read(&hash).await?;
        Ok((permit, tier, size, chunks))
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
        let permit = state.acquire_body()?;
        let reservation = state
            .disk
            .reserve_write(&hash, body.size_hint().lower())
            .await?;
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
                    uploads.enqueue(object, size, Some(digest))?;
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
