// --- [COMPOSITION] ---------------------------------------------------------------------

mod auth;
mod config;
mod disk;
mod error;
mod hash;
mod remote;
mod server;
mod telemetry;
mod upload;

use std::process::ExitCode;
use std::sync::Arc;
use std::sync::atomic::Ordering;

use tokio::net::TcpListener;
use tokio::sync::watch;
use tracing_subscriber::EnvFilter;

use crate::auth::Authorizer;
use crate::config::Config;
use crate::disk::DiskCache;
use crate::error::CacheError;
use crate::remote::RemoteStore;
use crate::server::{AppState, FetchFlights};
use crate::telemetry::TelemetrySession;
use crate::upload::UploadQueue;

// --- [OPERATIONS] ----------------------------------------------------------------------

async fn shutdown_signal() {
    let ctrl_c = async {
        _ = tokio::signal::ctrl_c().await;
    };
    #[cfg(unix)]
    let terminate = async {
        if let Ok(mut sigterm) =
            tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
        {
            _ = sigterm.recv().await;
        }
    };
    #[cfg(not(unix))]
    let terminate = std::future::pending::<()>();

    tokio::select! {
        () = ctrl_c => {}
        () = terminate => {}
    }
}

async fn run() -> Result<(), CacheError> {
    let config = Config::from_env()?;
    let cache_dir = config.cache_dir()?;
    let listen_addr = config.listen();
    let stream_buffer_bytes = config.stream_buffer_bytes.get();
    let max_object_bytes = config.max_object_bytes();

    let mut telemetry_session = TelemetrySession::init()?;
    let telemetry = telemetry_session.telemetry();
    let disk = DiskCache::open_and_hydrate(cache_dir, config.max_disk_bytes).await?;
    let remote = Arc::new(RemoteStore::new(
        &config.s3,
        stream_buffer_bytes,
        config.upload.concurrency,
    ));
    let auth = Authorizer::new(&config.read_write_token, config.read_only_token());
    let (uploads, upload_worker) =
        UploadQueue::spawn(Arc::clone(&remote), Arc::clone(&telemetry), &config.upload);
    let upload_depth = uploads.depth_handle();
    telemetry_session.observe_runtime(&disk, &upload_depth);

    let (shutdown_tx, shutdown_rx) = watch::channel(false);
    let evictor = tokio::spawn(Arc::clone(&disk).run_evictor(Arc::clone(&telemetry), shutdown_rx));

    let state = AppState {
        auth,
        disk,
        remote,
        uploads,
        telemetry,
        remote_fetches: FetchFlights::default(),
        stream_buffer_bytes,
        max_object_bytes,
    };
    let listener = TcpListener::bind(listen_addr)
        .await
        .map_err(|source| CacheError::Bind {
            addr: listen_addr,
            source,
        })?;
    tracing::info!(addr = %listen_addr, "listening");

    let serve_result = axum::serve(listener, server::router(state))
        .with_graceful_shutdown(shutdown_signal())
        .await
        .map_err(|source| CacheError::Bind {
            addr: listen_addr,
            source,
        });

    let pending = upload_depth.load(Ordering::Relaxed);
    tracing::info!(
        pending_uploads = pending,
        drain_timeout_secs = config.shutdown_drain_timeout.as_secs(),
        "http server drained; flushing queued remote uploads"
    );
    match tokio::time::timeout(config.shutdown_drain_timeout, upload_worker).await {
        Ok(Ok(())) => tracing::info!("all queued remote uploads drained cleanly"),
        Ok(Err(err)) => tracing::error!(error = %err, "upload worker exited abnormally"),
        Err(_) => tracing::warn!(
            remaining_uploads = upload_depth.load(Ordering::Relaxed),
            "timed out waiting for queued remote uploads to drain"
        ),
    }

    _ = shutdown_tx.send(true);
    _ = evictor.await;
    telemetry_session.shutdown();
    serve_result
}

#[tokio::main]
async fn main() -> ExitCode {
    tracing_subscriber::fmt()
        .with_env_filter(
            EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new("info")),
        )
        .init();

    run().await.map_or_else(
        |err| {
            tracing::error!(error = %err, "nx-cache exited with error");
            ExitCode::FAILURE
        },
        |()| ExitCode::SUCCESS,
    )
}
