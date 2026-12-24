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

use std::error::Error;
use std::sync::Arc;

use clap::Parser;
use opentelemetry_appender_tracing::layer::OpenTelemetryTracingBridge;
use rustix::net::sockopt;
use tokio::net::TcpListener;
use tokio::runtime::Runtime;
use tokio::signal::unix::{SignalKind, signal};
use tokio::sync::watch;
use tokio::task;
use tracing_subscriber::layer::SubscriberExt;
use tracing_subscriber::util::SubscriberInitExt;
use tracing_subscriber::{EnvFilter, fmt};

use crate::auth::Authorizer;
use crate::config::Config;
use crate::disk::{BUFFER_BYTES, DiskCache};
use crate::remote::RemoteStore;
use crate::server::{AppState, Tasks};
use crate::telemetry::Telemetry;
use crate::upload::UploadQueue;

// --- [OPERATIONS] ----------------------------------------------------------------------

async fn serve(config: Config, telemetry: Arc<Telemetry>) -> Result<(), Box<dyn Error>> {
    let mut interrupt = signal(SignalKind::interrupt())?;
    let mut terminate = signal(SignalKind::terminate())?;
    let listener = TcpListener::bind((config.bind_address, config.port)).await?;
    sockopt::set_socket_send_buffer_size(&listener, BUFFER_BYTES)?;
    let remote = Arc::new(RemoteStore::new(&config.s3)?);
    let (stop_service, shutdown) = watch::channel(false);
    let (stop_reclaim, reclaim_shutdown) = watch::channel(false);
    let (disk, unfinished, reclaim) =
        DiskCache::load(config.cache_directory, reclaim_shutdown).await?;
    telemetry.observe(&disk);
    let (uploads, worker) = UploadQueue::spawn(
        Arc::clone(&remote),
        Arc::clone(&telemetry),
        unfinished,
        shutdown.clone(),
    );
    let discovery = Arc::clone(&remote).spawn_index(shutdown);
    let (tasks, mut tasks_done) = Tasks::new();
    tracing::info!(address = %listener.local_addr()?, "listening");
    let router = server::router(AppState::new(
        Authorizer::new(&config.service_access_token),
        disk,
        remote,
        uploads,
        telemetry,
        tasks,
    ));

    let signal_stop = stop_service.clone();
    let served = axum::serve(listener, router)
        .with_graceful_shutdown(async move {
            tokio::select! {
                _ = interrupt.recv() => {}
                _ = terminate.recv() => {}
            }
            _ = signal_stop.send(true);
        })
        .await;
    _ = stop_service.send(true);
    _ = tasks_done.recv().await;
    let uploaded = worker.await;
    _ = stop_reclaim.send(true);
    let reclaimed = reclaim.await;
    let discovered = discovery.await;
    served?;
    uploaded?;
    reclaimed?;
    discovered?;
    tracing::info!("every request and upload finished");
    Ok(())
}

fn main() -> Result<(), Box<dyn Error>> {
    let config = Config::parse();
    let (logs, metrics, telemetry) = Telemetry::start()?;
    tracing_subscriber::registry()
        .with(EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new("info")))
        .with(fmt::layer())
        .with(OpenTelemetryTracingBridge::new(&logs))
        .init();
    Runtime::new()?.block_on(async {
        let served = serve(config, telemetry)
            .await
            .inspect_err(|error| tracing::error!(%error, "nx-cache exited with error"));
        _ = task::spawn_blocking(move || {
            _ = metrics
                .shutdown()
                .inspect_err(|error| tracing::warn!(%error, "final metrics were not exported"));
            _ = logs.shutdown();
        })
        .await;
        served
    })
}
