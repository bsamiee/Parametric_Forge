// --- [COMPOSITION] ---------------------------------------------------------------------

mod auth;
mod config;
mod disk;
mod error;
mod hash;
mod metrics;
mod remote;
mod server;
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
use crate::metrics::Metrics;
use crate::remote::RemoteStore;
use crate::server::AppState;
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
    let disk = DiskCache::open_and_hydrate(config.cache_dir.clone(), config.max_disk_bytes).await?;
    let remote = Arc::new(RemoteStore::new(&config.s3));
    let metrics = Arc::new(Metrics::new());
    let auth = Authorizer::new(&config.read_write_token, config.read_only_token.as_deref());
    let (uploads, upload_worker) = UploadQueue::spawn(
        Arc::clone(&remote),
        Arc::clone(&metrics),
        config.upload.clone(),
    );
    let upload_depth = uploads.depth_handle();

    let (shutdown_tx, shutdown_rx) = watch::channel(false);
    let evictor = tokio::spawn(Arc::clone(&disk).run_evictor(config.evict_sweep, shutdown_rx));

    let state = AppState {
        auth,
        disk,
        remote,
        uploads,
        metrics,
        stream_buffer_bytes: config.stream_buffer_bytes,
    };
    let listener = TcpListener::bind(config.listen)
        .await
        .map_err(|source| CacheError::Bind {
            addr: config.listen,
            source,
        })?;
    tracing::info!(addr = %config.listen, "listening");

    let serve_result = axum::serve(listener, server::router(state))
        .with_graceful_shutdown(shutdown_signal())
        .await
        .map_err(|source| CacheError::Bind {
            addr: config.listen,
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
