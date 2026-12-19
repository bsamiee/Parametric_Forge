use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use opentelemetry::KeyValue;
use opentelemetry::metrics::{Counter, Histogram, MeterProvider, ObservableGauge};
use opentelemetry_otlp::{MetricExporter, Protocol, WithExportConfig};
use opentelemetry_sdk::Resource;
use opentelemetry_sdk::metrics::{SdkMeterProvider, Temporality};
use opentelemetry_semantic_conventions::attribute::{
    HTTP_REQUEST_METHOD, HTTP_RESPONSE_STATUS_CODE, HTTP_ROUTE, NETWORK_IO_DIRECTION,
    SERVICE_VERSION,
};

use crate::disk::DiskCache;
use crate::error::CacheError;

// --- [CONSTANTS] -----------------------------------------------------------------------

const CACHE_ROUTE: &str = "/v1/cache/{hash}";
const CACHE_OPERATION: &str = "cache.operation";
const CACHE_OUTCOME: &str = "cache.outcome";
const CACHE_TIER: &str = "cache.tier";
const CACHE_EVICTION_REASON: &str = "cache.eviction.reason";
const HTTP_DURATION_BUCKETS: [f64; 14] = [
    0.005, 0.01, 0.025, 0.05, 0.075, 0.1, 0.25, 0.5, 0.75, 1.0, 2.5, 5.0, 7.5, 10.0,
];

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum CacheTier {
    Disk,
    R2,
}

impl CacheTier {
    const fn as_str(self) -> &'static str {
        match self {
            Self::Disk => "disk",
            Self::R2 => "r2",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum IoDirection {
    Transmit,
    Receive,
}

impl IoDirection {
    const fn as_str(self) -> &'static str {
        match self {
            Self::Transmit => "transmit",
            Self::Receive => "receive",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum EvictionReason {
    Corrupt,
    Capacity,
}

impl EvictionReason {
    const fn as_str(self) -> &'static str {
        match self {
            Self::Corrupt => "corrupt",
            Self::Capacity => "capacity",
        }
    }
}

// --- [SERVICES] ------------------------------------------------------------------------

#[derive(Debug)]
pub(crate) struct Telemetry {
    requests: Counter<u64>,
    io_bytes: Counter<u64>,
    request_duration: Histogram<f64>,
    upload_failures: Counter<u64>,
    disk_evictions: Counter<u64>,
}

impl Telemetry {
    fn from_provider(provider: &SdkMeterProvider) -> Self {
        let meter = provider.meter(env!("CARGO_PKG_NAME"));
        Self {
            requests: meter
                .u64_counter("cache.requests")
                .with_unit("{request}")
                .with_description("Artifact cache read and write operations")
                .build(),
            io_bytes: meter
                .u64_counter("cache.io")
                .with_unit("By")
                .with_description("Artifact cache bytes transferred")
                .build(),
            request_duration: meter
                .f64_histogram("http.server.request.duration")
                .with_unit("s")
                .with_description("Duration of HTTP server requests")
                .with_boundaries(HTTP_DURATION_BUCKETS.to_vec())
                .build(),
            upload_failures: meter
                .u64_counter("cache.upload.failures")
                .with_unit("{failure}")
                .with_description("Failed background uploads to remote object storage")
                .build(),
            disk_evictions: meter
                .u64_counter("cache.disk.evictions")
                .with_unit("{eviction}")
                .with_description("Local disk cache entries evicted")
                .build(),
        }
    }

    pub(crate) fn record_get_hit(&self, tier: CacheTier, elapsed: Duration) {
        self.requests.add(
            1,
            &[
                KeyValue::new(CACHE_OPERATION, "get"),
                KeyValue::new(CACHE_OUTCOME, "hit"),
                KeyValue::new(CACHE_TIER, tier.as_str()),
            ],
        );
        self.request_duration.record(
            elapsed.as_secs_f64(),
            &[
                KeyValue::new(HTTP_REQUEST_METHOD, "GET"),
                KeyValue::new(HTTP_ROUTE, CACHE_ROUTE),
                KeyValue::new(HTTP_RESPONSE_STATUS_CODE, 200_i64),
                KeyValue::new(CACHE_OUTCOME, "hit"),
                KeyValue::new(CACHE_TIER, tier.as_str()),
            ],
        );
    }

    pub(crate) fn record_get_miss(&self, elapsed: Duration) {
        self.requests.add(
            1,
            &[
                KeyValue::new(CACHE_OPERATION, "get"),
                KeyValue::new(CACHE_OUTCOME, "miss"),
            ],
        );
        self.request_duration.record(
            elapsed.as_secs_f64(),
            &[
                KeyValue::new(HTTP_REQUEST_METHOD, "GET"),
                KeyValue::new(HTTP_ROUTE, CACHE_ROUTE),
                KeyValue::new(HTTP_RESPONSE_STATUS_CODE, 404_i64),
                KeyValue::new(CACHE_OUTCOME, "miss"),
            ],
        );
    }

    pub(crate) fn record_put(&self, bytes: u64, elapsed: Duration) {
        self.requests.add(
            1,
            &[
                KeyValue::new(CACHE_OPERATION, "put"),
                KeyValue::new(CACHE_OUTCOME, "stored"),
                KeyValue::new(CACHE_TIER, CacheTier::Disk.as_str()),
            ],
        );
        self.add_io_bytes(IoDirection::Receive, CacheTier::Disk, bytes);
        self.request_duration.record(
            elapsed.as_secs_f64(),
            &[
                KeyValue::new(HTTP_REQUEST_METHOD, "PUT"),
                KeyValue::new(HTTP_ROUTE, CACHE_ROUTE),
                KeyValue::new(HTTP_RESPONSE_STATUS_CODE, 200_i64),
                KeyValue::new(CACHE_OUTCOME, "stored"),
                KeyValue::new(CACHE_TIER, CacheTier::Disk.as_str()),
            ],
        );
    }

    pub(crate) fn add_io_bytes(&self, direction: IoDirection, tier: CacheTier, bytes: u64) {
        self.io_bytes.add(
            bytes,
            &[
                KeyValue::new(NETWORK_IO_DIRECTION, direction.as_str()),
                KeyValue::new(CACHE_TIER, tier.as_str()),
            ],
        );
    }

    pub(crate) fn record_upload_failure(&self) {
        self.upload_failures.add(1, &[]);
    }

    pub(crate) fn record_eviction(&self, reason: EvictionReason, count: u64) {
        self.disk_evictions
            .add(count, &[KeyValue::new(CACHE_EVICTION_REASON, reason.as_str())]);
    }
}

#[derive(Debug)]
pub(crate) struct TelemetrySession {
    provider: SdkMeterProvider,
    telemetry: Arc<Telemetry>,
    gauges: Vec<ObservableGauge<u64>>,
}

impl TelemetrySession {
    pub(crate) fn init() -> Result<Self, CacheError> {
        let exporter = MetricExporter::builder()
            .with_http()
            .with_protocol(Protocol::HttpBinary)
            .with_temporality(Temporality::Cumulative)
            .build()
            .map_err(|source| CacheError::Telemetry {
                detail: source.to_string(),
            })?;
        let resource = Resource::builder()
            .with_service_name(env!("CARGO_PKG_NAME"))
            .with_attribute(KeyValue::new(SERVICE_VERSION, env!("CARGO_PKG_VERSION")))
            .build();
        let provider = SdkMeterProvider::builder()
            .with_periodic_exporter(exporter)
            .with_resource(resource)
            .build();
        let telemetry = Arc::new(Telemetry::from_provider(&provider));
        Ok(Self {
            provider,
            telemetry,
            gauges: Vec::new(),
        })
    }

    pub(crate) fn telemetry(&self) -> Arc<Telemetry> {
        Arc::clone(&self.telemetry)
    }

    pub(crate) fn observe_runtime(
        &mut self,
        disk: &Arc<DiskCache>,
        upload_depth: &Arc<AtomicUsize>,
    ) {
        let meter = self.provider.meter(env!("CARGO_PKG_NAME"));
        let disk_usage_ref = Arc::clone(disk);
        let disk_usage = meter
            .u64_observable_gauge("cache.disk.usage")
            .with_unit("By")
            .with_description("Bytes currently stored in local disk cache")
            .with_callback(move |observer| {
                observer.observe(disk_usage_ref.stats().total_bytes, &[]);
            })
            .build();
        let disk_limit_bytes = disk.max_bytes();
        let disk_limit = meter
            .u64_observable_gauge("cache.disk.limit")
            .with_unit("By")
            .with_description("Configured byte limit of local disk cache")
            .with_callback(move |observer| {
                observer.observe(disk_limit_bytes, &[]);
            })
            .build();
        let disk_entries_ref = Arc::clone(disk);
        let disk_entries = meter
            .u64_observable_gauge("cache.disk.entries")
            .with_unit("{entry}")
            .with_description("Artifacts currently stored in local disk cache")
            .with_callback(move |observer| {
                let entries = u64::try_from(disk_entries_ref.stats().entries).unwrap_or(u64::MAX);
                observer.observe(entries, &[]);
            })
            .build();
        let queue_depth_ref = Arc::clone(upload_depth);
        let queue_depth = meter
            .u64_observable_gauge("cache.upload.queue.depth")
            .with_unit("{job}")
            .with_description("Queued background uploads awaiting remote object storage")
            .with_callback(move |observer| {
                let depth =
                    u64::try_from(queue_depth_ref.load(Ordering::Relaxed)).unwrap_or(u64::MAX);
                observer.observe(depth, &[]);
            })
            .build();
        self.gauges
            .extend([disk_usage, disk_limit, disk_entries, queue_depth]);
    }

    pub(crate) fn shutdown(self) {
        drop(self.gauges);
        if let Err(err) = self.provider.shutdown() {
            tracing::warn!(error = %err, "failed to flush telemetry meter provider on shutdown");
        }
    }
}
