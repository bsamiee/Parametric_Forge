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

use std::collections::HashSet;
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
use tokio_util::task::TaskTracker;
use tracing_subscriber::layer::SubscriberExt;
use tracing_subscriber::util::SubscriberInitExt;
use tracing_subscriber::{EnvFilter, fmt};

use crate::auth::Authorizer;
use crate::config::Config;
use crate::disk::{BUFFER_BYTES, DiskCache};
use crate::remote::RemoteStore;
use crate::server::AppState;
use crate::telemetry::Telemetry;
use crate::upload::UploadQueue;

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) enum Shutdown {
    Running,
    Draining,
    Closing,
    Stopping,
}

// --- [OPERATIONS] ----------------------------------------------------------------------

async fn serve(config: Config, telemetry: Arc<Telemetry>) -> Result<(), Box<dyn Error>> {
    let mut interrupt = signal(SignalKind::interrupt())?;
    let mut terminate = signal(SignalKind::terminate())?;
    let listener = TcpListener::bind((config.bind_address, config.port)).await?;
    sockopt::set_socket_send_buffer_size(&listener, BUFFER_BYTES)?;
    let remote = Arc::new(RemoteStore::new(&config.s3)?);
    let (stop, shutdown) = watch::channel(Shutdown::Running);
    let (disk, unfinished, reclaim) =
        DiskCache::load(config.cache_directory, shutdown.clone()).await?;
    telemetry.observe(&disk);
    let pending: HashSet<_> = unfinished
        .iter()
        .map(|(object, _)| object.hash().clone())
        .collect();
    let (uploads, worker) = UploadQueue::spawn(
        Arc::clone(&remote),
        Arc::clone(&telemetry),
        unfinished,
        shutdown.clone(),
    );
    let discovery = Arc::clone(&remote).spawn_index(pending, shutdown.clone());
    let tasks = TaskTracker::new();
    tracing::info!(address = %listener.local_addr()?, "listening");
    let router = server::router(AppState::new(
        Authorizer::new(&config.service_access_token),
        disk,
        remote,
        uploads,
        telemetry,
        tasks.clone(),
        shutdown,
    ));

    let signal_stop = stop.clone();
    let served = axum::serve(listener, router)
        .with_graceful_shutdown(async move {
            tokio::select! {
                _ = interrupt.recv() => {}
                _ = terminate.recv() => {}
            }
            _ = signal_stop.send_replace(Shutdown::Draining);
        })
        .await;
    _ = stop.send_replace(Shutdown::Closing);
    tasks.close();
    tasks.wait().await;
    let uploaded = worker.await;
    _ = stop.send_replace(Shutdown::Stopping);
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
