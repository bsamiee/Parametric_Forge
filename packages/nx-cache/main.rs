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
use std::io;
use std::process::ExitCode;
use std::sync::Arc;

use clap::Parser;
use rustix::net::sockopt;
use tokio::net::TcpListener;
use tokio::runtime::Runtime;
use tokio::signal::unix::{SignalKind, signal};
use tokio_util::sync::CancellationToken;
use tracing_subscriber::EnvFilter;

use crate::auth::Authorizer;
use crate::config::Config;
use crate::disk::DiskCache;
use crate::remote::RemoteStore;
use crate::server::AppState;
use crate::telemetry::Telemetry;
use crate::upload::UploadQueue;

// --- [OPERATIONS] ----------------------------------------------------------------------

async fn terminated() -> io::Result<()> {
    let mut interrupt = signal(SignalKind::interrupt())?;
    let mut terminate = signal(SignalKind::terminate())?;
    tokio::select! {
        _ = interrupt.recv() => {}
        _ = terminate.recv() => {}
    }
    Ok(())
}

async fn serve(config: Config, telemetry: Arc<Telemetry>) -> Result<(), Box<dyn Error>> {
    let (disk, unfinished) = DiskCache::load(
        config.cache_directory,
        config.max_disk_bytes,
        config.stream_buffer_bytes.get(),
        Arc::clone(&telemetry),
    )
    .await?;
    telemetry.observe(&disk);
    let remote = Arc::new(RemoteStore::new(&config.s3)?);
    let (uploads, worker) = UploadQueue::spawn(
        Arc::clone(&remote),
        Arc::clone(&telemetry),
        config.upload_concurrency,
        unfinished,
    );
    let listener = TcpListener::bind((config.bind_address, config.port)).await?;
    sockopt::set_socket_send_buffer_size(&listener, config.stream_buffer_bytes.get())?;
    tracing::info!(address = %listener.local_addr()?, "listening");
    let router = server::router(AppState {
        auth: Authorizer::new(&config.service_access_token),
        disk,
        remote,
        uploads,
        telemetry,
        fills: Arc::default(),
        max_object_bytes: config.max_object_bytes.min(config.max_disk_bytes),
    });

    let stopping = CancellationToken::new();
    let drained = async {
        axum::serve(listener, router)
            .with_graceful_shutdown(stopping.clone().cancelled_owned())
            .await?;
        worker.await?;
        tracing::info!("every request and upload finished");
        Ok(())
    };
    let expired = async {
        terminated().await?;
        stopping.cancel();
        tokio::time::sleep(config.shutdown_drain_timeout).await;
        tracing::warn!("drain deadline passed; the next start resumes unfinished uploads");
        Ok(())
    };
    tokio::select! {
        finished = drained => finished,
        abandoned = expired => abandoned,
    }
}

fn run(config: Config) -> Result<(), Box<dyn Error>> {
    let (provider, telemetry) = Telemetry::start()?;
    let served = Runtime::new()?.block_on(serve(config, telemetry));
    _ = provider
        .shutdown()
        .inspect_err(|error| tracing::warn!(%error, "final metrics were not exported"));
    served
}

fn main() -> ExitCode {
    tracing_subscriber::fmt()
        .with_env_filter(
            EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new("info")),
        )
        .init();
    run(Config::parse()).map_or_else(
        |error| {
            tracing::error!(%error, "nx-cache exited with error");
            ExitCode::FAILURE
        },
        |()| ExitCode::SUCCESS,
    )
}
