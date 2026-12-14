use std::collections::HashMap;
use std::io;
use std::sync::{Arc, Mutex, PoisonError};

use axum::Json;
use axum::Router;
use axum::body::Body;
use axum::extract::{Path, State};
use axum::http::{HeaderMap, StatusCode, header};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use bytes::Bytes;
use futures_util::stream::{self, Stream, StreamExt, TryStreamExt};
use serde::Serialize;
use tokio::fs::File;
use tokio::io::{AsyncReadExt, AsyncWriteExt, BufWriter};
use tokio::sync::{mpsc, watch};
use tokio::time::Instant;
use tokio_util::io::ReaderStream;

use crate::auth::{Authorizer, Operation};
use crate::disk::{CommitKind, DiskCache, LocalRead, TempFileGuard};
use crate::error::CacheError;
use crate::hash::CacheHash;
use crate::metrics::{LatencyTier, Metrics, StatsSnapshot};
use crate::remote::{RemoteObject, RemoteStore};
use crate::upload::{UploadJob, UploadQueue};

// --- [CONSTANTS] -----------------------------------------------------------------------

const STREAM_CHANNEL_CAPACITY: usize = 8;

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum FetchStatus {
    Pending,
    Ready,
    NotFound,
    DirectFallback,
    Failed,
}

#[derive(Debug, Clone, Copy, Serialize)]
#[serde(rename_all = "lowercase")]
enum HealthStatus {
    Ok,
    Degraded,
}

enum TeeMessage {
    Chunk(Bytes),
    Finish,
}

enum FlightRole {
    Leader(FlightGuard),
    Follower(watch::Receiver<FetchStatus>),
}

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Default, Clone)]
pub(crate) struct FetchFlights {
    active: Arc<Mutex<HashMap<CacheHash, watch::Receiver<FetchStatus>>>>,
}

impl FetchFlights {
    fn join(&self, hash: &CacheHash) -> FlightRole {
        let mut active = self.active.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(receiver) = active.get(hash) {
            return FlightRole::Follower(receiver.clone());
        }
        let (sender, receiver) = watch::channel(FetchStatus::Pending);
        active.insert(hash.clone(), receiver);
        drop(active);
        FlightRole::Leader(FlightGuard {
            active: Arc::clone(&self.active),
            hash: hash.clone(),
            sender,
            finished: false,
        })
    }
}

struct FlightGuard {
    active: Arc<Mutex<HashMap<CacheHash, watch::Receiver<FetchStatus>>>>,
    hash: CacheHash,
    sender: watch::Sender<FetchStatus>,
    finished: bool,
}

impl FlightGuard {
    fn finish(mut self, status: FetchStatus) {
        self.finished = true;
        _ = self.sender.send_replace(status);
        let mut active = self.active.lock().unwrap_or_else(PoisonError::into_inner);
        active.remove(&self.hash);
    }
}

impl Drop for FlightGuard {
    fn drop(&mut self) {
        if !self.finished {
            _ = self.sender.send_replace(FetchStatus::Failed);
            let mut active = self.active.lock().unwrap_or_else(PoisonError::into_inner);
            active.remove(&self.hash);
        }
    }
}

#[derive(Debug, Clone)]
pub(crate) struct AppState {
    pub(crate) auth: Authorizer,
    pub(crate) disk: Arc<DiskCache>,
    pub(crate) remote: Arc<RemoteStore>,
    pub(crate) uploads: UploadQueue,
    pub(crate) metrics: Arc<Metrics>,
    pub(crate) remote_fetches: FetchFlights,
    pub(crate) stream_buffer_bytes: usize,
    pub(crate) max_object_bytes: u64,
}

#[derive(Debug, Serialize)]
struct HealthBody {
    status: HealthStatus,
    disk_ok: bool,
    remote_ok: bool,
    disk_bytes: u64,
    entries: usize,
}

struct LocalStreamState {
    first: Option<Bytes>,
    reader: ReaderStream<File>,
    disk: Arc<DiskCache>,
    metrics: Arc<Metrics>,
    hash: CacheHash,
    expected_size: u64,
    bytes_sent: u64,
}

// --- [COMPOSITION] ---------------------------------------------------------------------

pub(crate) fn router(state: AppState) -> Router {
    Router::new()
        .route(
            "/v1/cache/{hash}",
            get(get_artifact).head(head_artifact).put(put_artifact),
        )
        .route("/health", get(health))
        .route("/stats", get(stats))
        .with_state(state)
}

// --- [OPERATIONS] ----------------------------------------------------------------------

async fn head_artifact(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(raw_hash): Path<String>,
) -> Result<Response, CacheError> {
    let started = Instant::now();
    state.auth.authorize(&headers, Operation::Read)?;
    let hash = CacheHash::parse(&raw_hash)?;

    if let Some(size) = state.disk.stat_local(&hash).await {
        state.metrics.record_nvme_hit();
        state
            .metrics
            .record_latency(LatencyTier::DiskHit, started.elapsed());
        return Ok(empty_artifact_response(Some(size)));
    }

    match state.remote.head(&hash).await {
        Ok(content_length) => {
            state.metrics.record_r2_hit();
            state
                .metrics
                .record_latency(LatencyTier::R2Hit, started.elapsed());
            Ok(empty_artifact_response(content_length))
        }
        Err(CacheError::NotFound) => {
            state.metrics.record_miss();
            Err(CacheError::NotFound)
        }
        Err(err) => Err(err),
    }
}

async fn get_artifact(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(raw_hash): Path<String>,
) -> Result<Response, CacheError> {
    let started = Instant::now();
    state.auth.authorize(&headers, Operation::Read)?;
    let hash = CacheHash::parse(&raw_hash)?;

    if let Some(response) = try_serve_local(&state, &hash, started).await {
        return Ok(response);
    }
    serve_remote(&state, hash, started).await
}

async fn try_serve_local(state: &AppState, hash: &CacheHash, started: Instant) -> Option<Response> {
    match state.disk.open_for_read(hash).await {
        LocalRead::Hit { mut file, size } => {
            match read_first_chunk(&mut file, size, state.stream_buffer_bytes).await {
                Ok(first_chunk) => {
                    state.metrics.record_nvme_hit();
                    state
                        .metrics
                        .record_latency(LatencyTier::DiskHit, started.elapsed());
                    let local_state = LocalStreamState {
                        first: (!first_chunk.is_empty()).then_some(first_chunk),
                        reader: ReaderStream::with_capacity(file, state.stream_buffer_bytes),
                        disk: Arc::clone(&state.disk),
                        metrics: Arc::clone(&state.metrics),
                        hash: hash.clone(),
                        expected_size: size,
                        bytes_sent: 0,
                    };
                    let body_stream = stream::try_unfold(local_state, next_local_chunk);
                    Some(
                        (
                            StatusCode::OK,
                            [
                                (
                                    header::CONTENT_TYPE,
                                    header::HeaderValue::from_static("application/octet-stream"),
                                ),
                                (header::CONTENT_LENGTH, header::HeaderValue::from(size)),
                            ],
                            Body::from_stream(body_stream),
                        )
                            .into_response(),
                    )
                }
                Err(err) => {
                    tracing::warn!(
                        hash = %hash,
                        error = %err,
                        "corrupt or truncated local cache read; evicting and falling back to remote"
                    );
                    state.disk.evict_corrupt(hash).await;
                    state.metrics.record_corrupt_eviction();
                    None
                }
            }
        }
        LocalRead::Corrupt => {
            state.metrics.record_corrupt_eviction();
            None
        }
        LocalRead::Miss => None,
    }
}

async fn serve_remote(
    state: &AppState,
    hash: CacheHash,
    started: Instant,
) -> Result<Response, CacheError> {
    match state.remote_fetches.join(&hash) {
        FlightRole::Leader(guard) => serve_remote_leader(state, hash, started, guard).await,
        FlightRole::Follower(mut rx) => {
            let outcome = rx
                .wait_for(|status| *status != FetchStatus::Pending)
                .await
                .map_or(FetchStatus::Failed, |status| *status);
            match outcome {
                FetchStatus::Ready => match try_serve_local(state, &hash, started).await {
                    Some(response) => Ok(response),
                    None => serve_remote_direct(state, &hash, started).await,
                },
                FetchStatus::NotFound => {
                    state.metrics.record_miss();
                    Err(CacheError::NotFound)
                }
                FetchStatus::DirectFallback => serve_remote_direct(state, &hash, started).await,
                FetchStatus::Failed | FetchStatus::Pending => Err(CacheError::Remote {
                    operation: "singleflight_get",
                    detail: "concurrent remote fetch failed".to_owned(),
                }),
            }
        }
    }
}

async fn serve_remote_leader(
    state: &AppState,
    hash: CacheHash,
    started: Instant,
    guard: FlightGuard,
) -> Result<Response, CacheError> {
    let remote_obj = match state.remote.get(&hash).await {
        Ok(obj) => obj,
        Err(CacheError::NotFound) => {
            guard.finish(FetchStatus::NotFound);
            state.metrics.record_miss();
            return Err(CacheError::NotFound);
        }
        Err(err) => {
            guard.finish(FetchStatus::Failed);
            return Err(err);
        }
    };

    state.metrics.record_r2_hit();
    state
        .metrics
        .record_latency(LatencyTier::R2Hit, started.elapsed());

    match state.disk.create_temp("get", &hash).await {
        Ok((file, temp_guard)) => {
            let content_length = remote_obj.content_length;
            let response_stream = spawn_tee_pump(
                Arc::clone(&state.disk),
                Arc::clone(&state.metrics),
                hash,
                remote_obj,
                file,
                temp_guard,
                state.stream_buffer_bytes,
                guard,
            );
            Ok(streaming_artifact_response(
                Body::from_stream(response_stream),
                content_length,
            ))
        }
        Err(err) => {
            tracing::warn!(hash = %hash, error = %err, "unable to open temp file for read-through tee");
            guard.finish(FetchStatus::DirectFallback);
            Ok(direct_remote_response(
                remote_obj,
                Arc::clone(&state.metrics),
                state.stream_buffer_bytes,
            ))
        }
    }
}

async fn serve_remote_direct(
    state: &AppState,
    hash: &CacheHash,
    started: Instant,
) -> Result<Response, CacheError> {
    let remote_obj = match state.remote.get(hash).await {
        Ok(obj) => obj,
        Err(CacheError::NotFound) => {
            state.metrics.record_miss();
            return Err(CacheError::NotFound);
        }
        Err(err) => return Err(err),
    };
    state.metrics.record_r2_hit();
    state
        .metrics
        .record_latency(LatencyTier::R2Hit, started.elapsed());
    Ok(direct_remote_response(
        remote_obj,
        Arc::clone(&state.metrics),
        state.stream_buffer_bytes,
    ))
}

fn direct_remote_response(
    remote_obj: RemoteObject,
    metrics: Arc<Metrics>,
    buffer_bytes: usize,
) -> Response {
    let content_length = remote_obj.content_length;
    let reader = ReaderStream::with_capacity(remote_obj.body.into_async_read(), buffer_bytes).map(
        move |item| {
            if let Ok(chunk) = &item {
                metrics.add_bytes_served(u64::try_from(chunk.len()).unwrap_or(0));
            }
            item
        },
    );
    streaming_artifact_response(Body::from_stream(reader), content_length)
}

#[expect(
    clippy::too_many_arguments,
    reason = "owns the decoupled remote pump, disk tee, metrics, and singleflight guard"
)]
fn spawn_tee_pump(
    disk: Arc<DiskCache>,
    metrics: Arc<Metrics>,
    hash: CacheHash,
    remote_obj: RemoteObject,
    file: File,
    temp_guard: TempFileGuard,
    buffer_bytes: usize,
    flight_guard: FlightGuard,
) -> impl Stream<Item = io::Result<Bytes>> {
    let expected_size = remote_obj.content_length;
    let (client_tx, mut client_rx) = mpsc::channel::<io::Result<Bytes>>(STREAM_CHANNEL_CAPACITY);
    let (tee_tx, tee_rx) = mpsc::channel::<TeeMessage>(STREAM_CHANNEL_CAPACITY);

    let tee_task = tokio::spawn(run_tee_writer(
        disk,
        hash,
        file,
        temp_guard,
        buffer_bytes,
        expected_size,
        tee_rx,
    ));

    tokio::spawn(async move {
        let mut reader =
            ReaderStream::with_capacity(remote_obj.body.into_async_read(), buffer_bytes);
        let mut client_open = true;
        let mut tee_open = true;

        let read_ok = loop {
            match reader.next().await {
                Some(Ok(chunk)) => {
                    let chunk_len = u64::try_from(chunk.len()).unwrap_or(0);
                    let tee_chunk = tee_open.then(|| chunk.clone());
                    let tee_fut = async {
                        match tee_chunk {
                            Some(bytes) => tee_tx.send(TeeMessage::Chunk(bytes)).await.is_ok(),
                            None => false,
                        }
                    };
                    let client_fut = async {
                        if client_open {
                            let sent = client_tx.send(Ok(chunk)).await.is_ok();
                            if sent {
                                metrics.add_bytes_served(chunk_len);
                            }
                            sent
                        } else {
                            false
                        }
                    };
                    let (next_tee, next_client) = tokio::join!(tee_fut, client_fut);
                    tee_open = next_tee;
                    client_open = next_client;
                    if !tee_open && !client_open {
                        break false;
                    }
                }
                Some(Err(err)) => {
                    if client_open {
                        _ = client_tx.send(Err(err)).await;
                    }
                    break false;
                }
                None => break true,
            }
        };

        drop(client_tx);
        if read_ok && tee_open {
            _ = tee_tx.send(TeeMessage::Finish).await;
        }
        drop(tee_tx);

        let status = if read_ok {
            tee_task.await.unwrap_or(FetchStatus::DirectFallback)
        } else {
            _ = tee_task.await;
            FetchStatus::Failed
        };
        flight_guard.finish(status);
    });

    stream::poll_fn(move |cx| client_rx.poll_recv(cx))
}

async fn run_tee_writer(
    disk: Arc<DiskCache>,
    hash: CacheHash,
    file: File,
    temp_guard: TempFileGuard,
    buffer_bytes: usize,
    expected_size: Option<u64>,
    mut rx: mpsc::Receiver<TeeMessage>,
) -> FetchStatus {
    let mut writer = BufWriter::with_capacity(buffer_bytes, file);
    let mut bytes_written = 0_u64;
    let mut finished = false;

    while let Some(msg) = rx.recv().await {
        match msg {
            TeeMessage::Chunk(chunk) => {
                if let Err(err) = writer.write_all(&chunk).await {
                    tracing::warn!(hash = %hash, error = %err, "disabling read-through tee after disk write error");
                    return FetchStatus::DirectFallback;
                }
                bytes_written =
                    bytes_written.saturating_add(u64::try_from(chunk.len()).unwrap_or(0));
            }
            TeeMessage::Finish => {
                finished = true;
                break;
            }
        }
    }

    if !finished {
        return FetchStatus::Failed;
    }
    if expected_size.is_some_and(|expected| expected != bytes_written) {
        tracing::warn!(
            hash = %hash,
            expected = ?expected_size,
            written = bytes_written,
            "skipping read-through commit after truncated remote stream"
        );
        return FetchStatus::Failed;
    }
    if let Err(err) = writer.flush().await {
        tracing::warn!(hash = %hash, error = %err, "failed to flush read-through tee");
        return FetchStatus::DirectFallback;
    }
    drop(writer);

    match disk
        .commit_temp(
            hash.clone(),
            temp_guard,
            bytes_written,
            CommitKind::ReadThrough,
        )
        .await
    {
        Ok(_) => FetchStatus::Ready,
        Err(err) => {
            tracing::warn!(hash = %hash, error = %err, "failed to commit read-through cache entry");
            FetchStatus::DirectFallback
        }
    }
}

async fn put_artifact(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(raw_hash): Path<String>,
    body: Body,
) -> Result<StatusCode, CacheError> {
    let started = Instant::now();
    state.auth.authorize(&headers, Operation::Write)?;
    validate_expect(&headers)?;
    validate_content_length(&headers, state.max_object_bytes)?;
    let hash = CacheHash::parse(&raw_hash)?;
    let _reservation = state.disk.begin_put(&hash)?;

    let (file, guard) = state.disk.create_temp("put", &hash).await?;
    let writer = BufWriter::with_capacity(state.stream_buffer_bytes, file);
    let tmp_path = guard.path();
    let max_object_bytes = state.max_object_bytes;
    let (mut writer, size) = body
        .into_data_stream()
        .map_err(CacheError::Body)
        .try_fold((writer, 0_u64), |(mut writer, written), chunk| async move {
            let next_written = written.saturating_add(u64::try_from(chunk.len()).unwrap_or(0));
            if next_written > max_object_bytes {
                return Err(CacheError::PayloadTooLarge);
            }
            writer
                .write_all(&chunk)
                .await
                .map_err(|source| CacheError::Disk {
                    path: tmp_path.to_path_buf(),
                    source,
                })?;
            Ok((writer, next_written))
        })
        .await?;

    writer.flush().await.map_err(|source| CacheError::Disk {
        path: guard.path().to_path_buf(),
        source,
    })?;
    drop(writer);

    if let Some((path, Some(pin))) = state
        .disk
        .commit_temp(hash.clone(), guard, size, CommitKind::Put)
        .await?
    {
        state
            .uploads
            .enqueue(UploadJob::new(hash, path, size, pin))
            .await;
    }

    state.metrics.add_bytes_stored(size);
    state
        .metrics
        .record_latency(LatencyTier::Put, started.elapsed());
    Ok(StatusCode::OK)
}

async fn health(State(state): State<AppState>) -> (StatusCode, Json<HealthBody>) {
    let (disk_ok, remote_ok) =
        tokio::join!(state.disk.probe_writable(), state.remote.check_health());
    let disk_usage = state.disk.stats();
    let (code, status) = if disk_ok && remote_ok {
        (StatusCode::OK, HealthStatus::Ok)
    } else {
        (StatusCode::SERVICE_UNAVAILABLE, HealthStatus::Degraded)
    };
    (
        code,
        Json(HealthBody {
            status,
            disk_ok,
            remote_ok,
            disk_bytes: disk_usage.total_bytes,
            entries: disk_usage.entries,
        }),
    )
}

async fn stats(
    State(state): State<AppState>,
    headers: HeaderMap,
) -> Result<Json<StatsSnapshot>, CacheError> {
    state.auth.authorize(&headers, Operation::Read)?;
    Ok(Json(state.metrics.snapshot(
        state.disk.stats(),
        state.disk.max_bytes(),
        state.uploads.depth(),
    )))
}

fn empty_artifact_response(content_length: Option<u64>) -> Response {
    streaming_artifact_response(Body::empty(), content_length)
}

fn streaming_artifact_response(body: Body, content_length: Option<u64>) -> Response {
    let mut response = (
        StatusCode::OK,
        [(header::CONTENT_TYPE, "application/octet-stream")],
        body,
    )
        .into_response();
    if let Some(len) = content_length {
        response
            .headers_mut()
            .insert(header::CONTENT_LENGTH, header::HeaderValue::from(len));
    }
    response
}

fn validate_expect(headers: &HeaderMap) -> Result<(), CacheError> {
    headers
        .get_all(header::EXPECT)
        .iter()
        .all(|value| {
            value
                .to_str()
                .is_ok_and(|text| text.trim().eq_ignore_ascii_case("100-continue"))
        })
        .then_some(())
        .ok_or(CacheError::ExpectationFailed)
}

fn validate_content_length(headers: &HeaderMap, max_object_bytes: u64) -> Result<(), CacheError> {
    let oversized = headers
        .get(header::CONTENT_LENGTH)
        .and_then(|value| value.to_str().ok())
        .and_then(|text| text.trim().parse::<u64>().ok())
        .is_some_and(|len| len > max_object_bytes);
    if oversized {
        Err(CacheError::PayloadTooLarge)
    } else {
        Ok(())
    }
}

async fn read_first_chunk(
    file: &mut File,
    expected_size: u64,
    buffer_bytes: usize,
) -> io::Result<Bytes> {
    if expected_size == 0 {
        return Ok(Bytes::new());
    }
    let cap = usize::try_from(expected_size)
        .unwrap_or(buffer_bytes)
        .min(buffer_bytes);
    let mut buf = Vec::with_capacity(cap);
    let read_len = file.read_buf(&mut buf).await?;
    if read_len == 0 {
        return Err(io::Error::new(
            io::ErrorKind::UnexpectedEof,
            "truncated local cache entry",
        ));
    }
    Ok(Bytes::from(buf))
}

async fn next_local_chunk(
    mut state: LocalStreamState,
) -> io::Result<Option<(Bytes, LocalStreamState)>> {
    let next = match state.first.take() {
        Some(chunk) => Some(Ok(chunk)),
        None => state.reader.next().await,
    };
    match next {
        Some(Ok(chunk)) => {
            let len = u64::try_from(chunk.len()).unwrap_or(0);
            state.bytes_sent = state.bytes_sent.saturating_add(len);
            state.metrics.add_bytes_served(len);
            Ok(Some((chunk, state)))
        }
        Some(Err(err)) => {
            tracing::warn!(
                hash = %state.hash,
                error = %err,
                "mid-stream local cache read failed; evicting corrupt entry"
            );
            state.disk.evict_corrupt(&state.hash).await;
            state.metrics.record_corrupt_eviction();
            Err(err)
        }
        None if state.bytes_sent == state.expected_size => Ok(None),
        None => {
            tracing::warn!(
                hash = %state.hash,
                expected = state.expected_size,
                sent = state.bytes_sent,
                "mid-stream local cache truncation detected; evicting entry"
            );
            state.disk.evict_corrupt(&state.hash).await;
            state.metrics.record_corrupt_eviction();
            Err(io::Error::new(
                io::ErrorKind::UnexpectedEof,
                "truncated local cache entry",
            ))
        }
    }
}
