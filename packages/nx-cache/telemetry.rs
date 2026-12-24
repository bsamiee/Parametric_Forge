use std::io;
use std::sync::Arc;
use std::time::Instant;

use axum::http::StatusCode;
use bytes::Bytes;
use opentelemetry::KeyValue;
use opentelemetry::metrics::{Counter, Histogram, Meter, MeterProvider, UpDownCounter};
use opentelemetry_otlp::{ExporterBuildError, LogExporter, MetricExporter};
use opentelemetry_sdk::Resource;
use opentelemetry_sdk::logs::SdkLoggerProvider;
use opentelemetry_sdk::metrics::SdkMeterProvider;
use opentelemetry_semantic_conventions::attribute::{
    HTTP_REQUEST_METHOD, HTTP_RESPONSE_STATUS_CODE, HTTP_ROUTE, NETWORK_IO_DIRECTION,
    SERVICE_VERSION,
};
use opentelemetry_semantic_conventions::metric::HTTP_SERVER_REQUEST_DURATION;

use crate::disk::DiskCache;
use crate::error::CacheError;
use crate::server::CACHE_ROUTE;

// --- [CONSTANTS] -----------------------------------------------------------------------

const DURATION_BUCKETS: [f64; 18] = [
    0.005, 0.01, 0.025, 0.05, 0.075, 0.1, 0.25, 0.5, 0.75, 1.0, 2.5, 5.0, 7.5, 10.0, 20.0, 30.0,
    60.0, 120.0,
];

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq, strum::IntoStaticStr)]
#[strum(serialize_all = "snake_case", const_into_str)]
pub(crate) enum Operation {
    Get,
    Put,
    Fill,
    Upload,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, strum::IntoStaticStr)]
#[strum(serialize_all = "snake_case", const_into_str)]
pub(crate) enum Outcome {
    Hit,
    Miss,
    Stored,
    Present,
    Rejected,
    Failed,
    Interrupted,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, strum::IntoStaticStr)]
#[strum(serialize_all = "snake_case", const_into_str)]
pub(crate) enum CacheTier {
    Disk,
    R2,
}

// --- [SERVICES] ------------------------------------------------------------------------

#[derive(Debug)]
pub(crate) struct ActiveUpload {
    telemetry: Arc<Telemetry>,
}

impl Drop for ActiveUpload {
    fn drop(&mut self) {
        self.telemetry.upload_active.add(-1, &[]);
    }
}

#[derive(Debug)]
pub(crate) struct Transfer {
    telemetry: Arc<Telemetry>,
    operation: Operation,
    started: Instant,
    tier: Option<CacheTier>,
    status: Option<StatusCode>,
    outcome: Outcome,
    pub(crate) bytes: u64,
}

impl Transfer {
    pub(crate) fn respond(&mut self, tier: CacheTier, size: u64) {
        self.tier = Some(tier);
        self.status = Some(StatusCode::OK);
        self.outcome = match size {
            0 => Outcome::Hit,
            _ => Outcome::Interrupted,
        };
        self.telemetry.first_byte.record(
            self.started.elapsed().as_secs_f64(),
            &[KeyValue::new("cache.tier", tier.into_str())],
        );
    }

    pub(crate) fn deliver(&mut self, chunk: &io::Result<Bytes>, size: u64) {
        self.bytes += chunk.as_ref().map_or(0, |bytes| bytes.len() as u64);
        self.outcome = match chunk {
            Ok(_) if self.bytes == size => Outcome::Hit,
            Ok(_) => Outcome::Interrupted,
            Err(_) => Outcome::Failed,
        };
    }

    pub(crate) const fn complete(&mut self, outcome: Outcome, bytes: u64) {
        self.status = Some(StatusCode::OK);
        self.outcome = outcome;
        self.bytes = bytes;
    }

    pub(crate) fn activate(&self) -> ActiveUpload {
        self.telemetry.upload_active.add(1, &[]);
        ActiveUpload {
            telemetry: Arc::clone(&self.telemetry),
        }
    }

    pub(crate) fn retry(&self) {
        self.telemetry.upload_retries.add(1, &[]);
    }

    pub(crate) fn fail(&mut self, error: &CacheError) {
        self.status = Some(error.status());
        self.outcome = match error.root() {
            CacheError::Conflict => Outcome::Present,
            CacheError::Overloaded => Outcome::Rejected,
            CacheError::Body(_) | CacheError::Closing | CacheError::Stopped(_) => {
                Outcome::Interrupted
            }
            CacheError::NotFound => Outcome::Miss,
            _ => Outcome::Failed,
        };
        if let CacheError::Disk(_) | CacheError::Remote(_) = error {
            tracing::error!(operation = self.operation.into_str(), %error, "transfer failed");
        }
    }
}

impl Drop for Transfer {
    fn drop(&mut self) {
        let telemetry = &self.telemetry;
        let (direction, method) = match self.operation {
            Operation::Get => ("transmit", Some("GET")),
            Operation::Put => ("receive", Some("PUT")),
            Operation::Fill => ("receive", None),
            Operation::Upload => ("transmit", None),
        };
        let request =
            method.into_iter().flat_map(|method| {
                [
                    KeyValue::new(HTTP_REQUEST_METHOD, method),
                    KeyValue::new(HTTP_ROUTE, CACHE_ROUTE),
                ]
                .into_iter()
                .chain(self.status.map(|status| {
                    KeyValue::new(HTTP_RESPONSE_STATUS_CODE, i64::from(status.as_u16()))
                }))
            });
        let attributes = [
            KeyValue::new("cache.operation", self.operation.into_str()),
            KeyValue::new("cache.outcome", self.outcome.into_str()),
            KeyValue::new(NETWORK_IO_DIRECTION, direction),
        ]
        .into_iter()
        .chain(
            self.tier
                .map(|tier| KeyValue::new("cache.tier", tier.into_str())),
        )
        .chain(request)
        .collect::<Vec<_>>();

        let (io, duration) = method.map_or(&telemetry.remote, |_| &telemetry.served);
        io.add(self.bytes, &attributes);
        duration.record(self.started.elapsed().as_secs_f64(), &attributes);
        _ = method.map(|_| telemetry.requests.add(1, &attributes));
        _ = (self.operation == Operation::Upload).then(|| telemetry.upload_depth.add(-1, &[]));
    }
}

#[derive(Debug)]
pub(crate) struct Telemetry {
    requests: Counter<u64>,
    first_byte: Histogram<f64>,
    served: (Counter<u64>, Histogram<f64>),
    remote: (Counter<u64>, Histogram<f64>),
    coalesced: Counter<u64>,
    upload_depth: UpDownCounter<i64>,
    upload_active: UpDownCounter<i64>,
    upload_retries: Counter<u64>,
    meter: Meter,
}

impl Telemetry {
    pub(crate) fn start()
    -> Result<(SdkLoggerProvider, SdkMeterProvider, Arc<Self>), ExporterBuildError> {
        let resource = Resource::builder()
            .with_service_name(env!("CARGO_PKG_NAME"))
            .with_attribute(KeyValue::new(SERVICE_VERSION, env!("CARGO_PKG_VERSION")))
            .build();
        let logs = SdkLoggerProvider::builder()
            .with_batch_exporter(LogExporter::builder().with_http().build()?)
            .with_resource(resource.clone())
            .build();
        let provider = SdkMeterProvider::builder()
            .with_periodic_exporter(MetricExporter::builder().with_http().build()?)
            .with_resource(resource)
            .build();
        let meter = provider.meter(env!("CARGO_PKG_NAME"));
        let bytes = |name: &'static str, description: &'static str| {
            meter
                .u64_counter(name)
                .with_unit("By")
                .with_description(description)
                .build()
        };
        let seconds = |name: &'static str, description: &'static str| {
            meter
                .f64_histogram(name)
                .with_unit("s")
                .with_description(description)
                .with_boundaries(DURATION_BUCKETS.to_vec())
                .build()
        };
        let telemetry = Self {
            requests: meter
                .u64_counter("cache.requests")
                .with_unit("{request}")
                .with_description("Artifact requests by operation and outcome")
                .build(),
            first_byte: seconds(
                "cache.first_byte.duration",
                "Time from an artifact request to its first byte",
            ),
            served: (
                bytes("cache.io", "Artifact bytes exchanged with clients"),
                seconds(
                    HTTP_SERVER_REQUEST_DURATION,
                    "Duration of HTTP server requests through the last byte or disconnect",
                ),
            ),
            remote: (
                bytes(
                    "cache.remote.io",
                    "Artifact bytes exchanged with object storage",
                ),
                seconds(
                    "cache.remote.duration",
                    "Time from the start of a fill or the acceptance of an upload to its end",
                ),
            ),
            coalesced: meter
                .u64_counter("cache.fill.coalesced")
                .with_unit("{request}")
                .with_description("Artifact requests that joined a running fill")
                .build(),
            upload_depth: meter
                .i64_up_down_counter("cache.upload.queue.depth")
                .with_unit("{job}")
                .with_description("Accepted artifacts awaiting object storage")
                .build(),
            upload_active: meter
                .i64_up_down_counter("cache.upload.active")
                .with_unit("{job}")
                .with_description("Artifacts actively transferring to object storage")
                .build(),
            upload_retries: meter
                .u64_counter("cache.upload.retries")
                .with_unit("{retry}")
                .with_description("Upload attempts retried after transient failures")
                .build(),
            meter,
        };
        telemetry.upload_depth.add(0, &[]);
        telemetry.upload_active.add(0, &[]);
        Ok((logs, provider, Arc::new(telemetry)))
    }

    pub(crate) fn begin(self: &Arc<Self>, operation: Operation) -> Transfer {
        _ = (operation == Operation::Upload).then(|| self.upload_depth.add(1, &[]));
        Transfer {
            telemetry: Arc::clone(self),
            operation,
            started: Instant::now(),
            tier: None,
            status: None,
            outcome: Outcome::Interrupted,
            bytes: 0,
        }
    }

    pub(crate) fn coalesced(&self) {
        self.coalesced.add(1, &[]);
    }

    pub(crate) fn observe(&self, disk: &Arc<DiskCache>) {
        let gauge = |name: &'static str, description: &'static str, read: fn(&DiskCache) -> u64| {
            let disk = Arc::clone(disk);
            _ = self
                .meter
                .u64_observable_gauge(name)
                .with_unit("By")
                .with_description(description)
                .with_callback(move |observer| observer.observe(read(&disk), &[]))
                .build();
        };
        gauge(
            "cache.disk.usage",
            "Bytes stored in the local disk cache",
            DiskCache::usage,
        );
        gauge(
            "cache.disk.unpersisted",
            "Bytes stored locally awaiting remote confirmation",
            DiskCache::unpersisted,
        );
        gauge(
            "cache.disk.limit",
            "Bytes the local disk cache may hold",
            |disk| disk.capacity(disk.usage()),
        );
    }
}
