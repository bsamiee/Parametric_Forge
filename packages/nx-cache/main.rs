// --- [COMPOSITION] ---------------------------------------------------------------------

mod config;
mod error;
mod server;
mod store;
mod telemetry;

use std::error::Error;
use std::sync::Arc;

use clap::Parser;
use opentelemetry_appender_tracing::layer::OpenTelemetryTracingBridge;
use rustix::net::sockopt;
use tokio::net::TcpListener;
use tokio::runtime::Runtime;
use tokio::signal::unix::{SignalKind, signal};
use tracing_subscriber::layer::SubscriberExt;
use tracing_subscriber::util::SubscriberInitExt;
use tracing_subscriber::{EnvFilter, fmt};

use crate::config::Config;
use crate::server::{AppState, BUFFER_BYTES};
use crate::store::Store;
use crate::telemetry::Telemetry;

// --- [OPERATIONS] ----------------------------------------------------------------------

async fn serve(config: Config, telemetry: Arc<Telemetry>) -> Result<(), Box<dyn Error>> {
    let mut interrupt = signal(SignalKind::interrupt())?;
    let mut terminate = signal(SignalKind::terminate())?;
    let listener = TcpListener::bind((config.bind_address, config.port)).await?;
    sockopt::set_socket_send_buffer_size(&listener, BUFFER_BYTES)?;
    let store = Arc::new(Store::open(config.cache_directory)?);
    telemetry.observe(&store);
    let state = Arc::new(AppState::new(
        &config.service_access_token,
        store,
        telemetry,
    ));
    tracing::info!(address = %listener.local_addr()?, "listening");

    axum::serve(listener, server::router(state))
        .with_graceful_shutdown(async move {
            tokio::select! {
                _ = interrupt.recv() => {}
                _ = terminate.recv() => {}
            }
        })
        .await?;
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
    let served = Runtime::new()?
        .block_on(serve(config, telemetry))
        .inspect_err(|error| tracing::error!(%error, "nx-cache exited with error"));
    _ = metrics
        .shutdown()
        .inspect_err(|error| tracing::warn!(%error, "final metrics were not exported"));
    _ = logs.shutdown();
    served
}
