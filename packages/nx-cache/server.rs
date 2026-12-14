use std::io;
use std::sync::Arc;

use axum::Json;
use axum::Router;
use axum::body::Body;
use axum::extract::{Path, State};
use axum::http::{HeaderMap, StatusCode, header};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use bytes::Bytes;
use futures_util::stream::{self, StreamExt, TryStreamExt};
use serde::Serialize;
use tokio::fs::File;
use tokio::io::{AsyncReadExt, AsyncWriteExt, BufWriter};
use tokio::time::Instant;
use tokio_util::io::ReaderStream;

use crate::auth::{Authorizer, Operation};
use crate::disk::{DiskCache, LocalRead, TempFileGuard};
use crate::error::CacheError;
use crate::hash::CacheHash;
use crate::metrics::{Metrics, StatsSnapshot};
use crate::remote::RemoteStore;
use crate::upload::{UploadJob, UploadQueue};

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone)]
pub(crate) struct AppState {
    pub(crate) auth: Authorizer,
    pub(crate) disk: Arc<DiskCache>,
    pub(crate) remote: Arc<RemoteStore>,
    pub(crate) uploads: UploadQueue,
    pub(crate) metrics: Arc<Metrics>,
    pub(crate) stream_buffer_bytes: usize,
}

#[derive(Debug, Serialize)]
struct HealthBody {
    status: &'static str,
    disk_ok: bool,
    remote_ok: bool,
    disk_bytes: u64,
    entries: usize,
}

struct TeeWriter {
    disk: Arc<DiskCache>,
    hash: CacheHash,
    writer: BufWriter<File>,
    guard: TempFileGuard,
    bytes_written: u64,
    expected_size: Option<u64>,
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
        .route("/v1/cache/{hash}", get(get_artifact).put(put_artifact))
        .route("/health", get(health))
        .route("/stats", get(stats))
        .with_state(state)
}

// --- [OPERATIONS] ----------------------------------------------------------------------

async fn get_artifact(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(raw_hash): Path<String>,
) -> Result<Response, CacheError> {
    let started = Instant::now();
    _ = state.auth.authorize(&headers, Operation::Read)?;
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
                    state.metrics.record_latency(started.elapsed());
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
    let remote_obj = match state.remote.get(&hash).await {
        Ok(obj) => obj,
        Err(CacheError::NotFound) => {
            state.metrics.record_miss();
            state.metrics.record_latency(started.elapsed());
            return Err(CacheError::NotFound);
        }
        Err(err) => {
            state.metrics.record_latency(started.elapsed());
            return Err(err);
        }
    };

    state.metrics.record_r2_hit();
    state.metrics.record_latency(started.elapsed());
    let reader =
        ReaderStream::with_capacity(remote_obj.body.into_async_read(), state.stream_buffer_bytes);
    let tee = match state.disk.create_temp("get", &hash).await {
        Ok((file, guard)) => Some(TeeWriter {
            disk: Arc::clone(&state.disk),
            hash,
            writer: BufWriter::with_capacity(state.stream_buffer_bytes, file),
            guard,
            bytes_written: 0,
            expected_size: remote_obj.content_length,
        }),
        Err(err) => {
            tracing::warn!(error = %err, "unable to open temp file for read-through tee");
            None
        }
    };
    let stream_metrics = Arc::clone(&state.metrics);

    let body_stream = stream::try_unfold(
        (reader, tee, stream_metrics),
        |(mut reader, tee, metrics)| async move {
            match reader.next().await {
                Some(Ok(chunk)) => {
                    metrics.add_bytes_served(u64::try_from(chunk.len()).unwrap_or(0));
                    let next_tee = write_tee_chunk(tee, &chunk).await;
                    Ok(Some((chunk, (reader, next_tee, metrics))))
                }
                Some(Err(err)) => Err(err),
                None => {
                    finish_tee(tee).await;
                    Ok(None)
                }
            }
        },
    );

    let mut response = (
        StatusCode::OK,
        [(header::CONTENT_TYPE, "application/octet-stream")],
        Body::from_stream(body_stream),
    )
        .into_response();
    if let Some(len) = remote_obj.content_length {
        response
            .headers_mut()
            .insert(header::CONTENT_LENGTH, header::HeaderValue::from(len));
    }
    Ok(response)
}

async fn put_artifact(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(raw_hash): Path<String>,
    body: Body,
) -> Result<StatusCode, CacheError> {
    let started = Instant::now();
    _ = state.auth.authorize(&headers, Operation::Write)?;
    validate_expect(&headers)?;
    let hash = CacheHash::parse(&raw_hash)?;
    let _reservation = state.disk.begin_put(&hash)?;

    let (file, guard) = state.disk.create_temp("put", &hash).await?;
    let writer = BufWriter::with_capacity(state.stream_buffer_bytes, file);
    let tmp_path = guard.path();
    let (mut writer, size) = body
        .into_data_stream()
        .map_err(CacheError::Body)
        .try_fold((writer, 0_u64), |(mut writer, written), chunk| async move {
            writer
                .write_all(&chunk)
                .await
                .map_err(|source| CacheError::Disk {
                    path: tmp_path.to_path_buf(),
                    source,
                })?;
            let next_written = written.saturating_add(u64::try_from(chunk.len()).unwrap_or(0));
            Ok((writer, next_written))
        })
        .await?;

    writer.flush().await.map_err(|source| CacheError::Disk {
        path: guard.path().to_path_buf(),
        source,
    })?;
    drop(writer);

    let (path, pin) = state
        .disk
        .commit_temp(hash.clone(), guard, size, true)
        .await?;
    if let Some(pin) = pin {
        state
            .uploads
            .enqueue(UploadJob::new(hash, path, size, pin))
            .await;
    }

    state.metrics.add_bytes_stored(size);
    state.metrics.record_latency(started.elapsed());
    Ok(StatusCode::OK)
}

async fn health(State(state): State<AppState>) -> (StatusCode, Json<HealthBody>) {
    let (disk_res, remote_ok) =
        tokio::join!(state.disk.probe_writable(), state.remote.check_health());
    let disk_ok = disk_res.is_ok();
    let disk_usage = state.disk.stats();
    let (code, status) = if disk_ok && remote_ok {
        (StatusCode::OK, "ok")
    } else {
        (StatusCode::SERVICE_UNAVAILABLE, "degraded")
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
    _ = state.auth.authorize(&headers, Operation::Read)?;
    Ok(Json(state.metrics.snapshot(
        state.disk.stats(),
        state.disk.max_bytes(),
        state.uploads.depth(),
    )))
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

async fn write_tee_chunk(tee: Option<TeeWriter>, chunk: &Bytes) -> Option<TeeWriter> {
    let mut tee = tee?;
    match tee.writer.write_all(chunk).await {
        Ok(()) => {
            tee.bytes_written = tee
                .bytes_written
                .saturating_add(u64::try_from(chunk.len()).unwrap_or(0));
            Some(tee)
        }
        Err(err) => {
            tracing::warn!(hash = %tee.hash, error = %err, "disabling read-through tee after disk write error");
            None
        }
    }
}

async fn finish_tee(tee: Option<TeeWriter>) {
    let Some(mut tee) = tee else {
        return;
    };
    if tee
        .expected_size
        .is_some_and(|expected| expected != tee.bytes_written)
    {
        tracing::warn!(
            hash = %tee.hash,
            expected = ?tee.expected_size,
            written = tee.bytes_written,
            "skipping read-through commit after truncated remote stream"
        );
        return;
    }
    if let Err(err) = tee.writer.flush().await {
        tracing::warn!(hash = %tee.hash, error = %err, "failed to flush read-through tee");
        return;
    }
    drop(tee.writer);
    if let Err(err) = tee
        .disk
        .commit_temp(tee.hash.clone(), tee.guard, tee.bytes_written, false)
        .await
    {
        tracing::warn!(hash = %tee.hash, error = %err, "failed to commit read-through cache entry");
    }
}
