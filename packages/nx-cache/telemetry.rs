use std::io;
use std::sync::Arc;
use std::time::Instant;

use axum::extract::MatchedPath;
use axum::http::StatusCode;
use bytes::Bytes;
use opentelemetry::KeyValue;
use opentelemetry::metrics::{Counter, Histogram, Meter, MeterProvider};
use opentelemetry_otlp::{ExporterBuildError, LogExporter, MetricExporter};
use opentelemetry_sdk::Resource;
use opentelemetry_sdk::logs::SdkLoggerProvider;
use opentelemetry_sdk::metrics::SdkMeterProvider;
use opentelemetry_semantic_conventions::attribute::{
    HTTP_REQUEST_METHOD, HTTP_RESPONSE_STATUS_CODE, HTTP_ROUTE, NETWORK_IO_DIRECTION,
    SERVICE_VERSION,
};
use opentelemetry_semantic_conventions::metric::HTTP_SERVER_REQUEST_DURATION;

use crate::error::CacheError;
use crate::store::Store;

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
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, strum::IntoStaticStr)]
#[strum(serialize_all = "snake_case", const_into_str)]
pub(crate) enum Outcome {
    Hit,
    Miss,
    Stored,
    Present,
    Refused,
    Failed,
    Interrupted,
}

// --- [SERVICES] ------------------------------------------------------------------------

#[derive(Debug)]
pub(crate) struct Transfer {
    telemetry: Arc<Telemetry>,
    operation: Operation,
    route: MatchedPath,
    namespace: Option<String>,
    started: Instant,
    status: Option<StatusCode>,
    outcome: Outcome,
    bytes: u64,
}

impl Transfer {
    pub(crate) fn namespace(&mut self, namespace: Option<&str>) {
        self.namespace = namespace.map(str::to_owned);
    }

    pub(crate) fn respond(&mut self) {
        self.status = Some(StatusCode::OK);
        self.telemetry
            .first_byte
            .record(self.started.elapsed().as_secs_f64(), &[]);
    }

    pub(crate) fn deliver(&mut self, chunk: &io::Result<Bytes>, size: u64) {
        self.bytes += chunk.as_ref().map_or(0, |bytes| bytes.len() as u64);
        self.outcome = match chunk {
            Ok(_) if self.bytes == size => Outcome::Hit,
            Ok(_) => Outcome::Interrupted,
            Err(error) => {
                tracing::error!(
                    operation = self.operation.into_str(),
                    %error,
                    "response stream failed"
                );
                Outcome::Failed
            }
        };
    }

    pub(crate) fn settle(&mut self, result: Result<(Outcome, u64), &CacheError>) {
        self.status = Some(result.map_or_else(CacheError::status, |_| StatusCode::OK));
        (self.outcome, self.bytes) = result.unwrap_or_else(|error| {
            let outcome = match error {
                CacheError::Conflict => Outcome::Present,
                CacheError::NotFound => Outcome::Miss,
                CacheError::Incomplete(_) | CacheError::Stopped(_) => Outcome::Interrupted,
                CacheError::Unauthorized | CacheError::Anonymous => Outcome::Refused,
                CacheError::InvalidKey | CacheError::Disk(_) => Outcome::Failed,
            };
            (outcome, self.bytes)
        });
        if let Err(error @ (CacheError::Disk(_) | CacheError::Stopped(_))) = result {
            tracing::error!(operation = self.operation.into_str(), %error, "transfer failed");
        }
    }
}

impl Drop for Transfer {
    fn drop(&mut self) {
        let telemetry = &self.telemetry;
        let (direction, method) = match self.operation {
            Operation::Get => ("transmit", "GET"),
            Operation::Put => ("receive", "PUT"),
        };
        let attributes = [
            KeyValue::new("cache.operation", self.operation.into_str()),
            KeyValue::new("cache.outcome", self.outcome.into_str()),
            KeyValue::new(NETWORK_IO_DIRECTION, direction),
            KeyValue::new(HTTP_REQUEST_METHOD, method),
            KeyValue::new(HTTP_ROUTE, self.route.as_str().to_owned()),
        ]
        .into_iter()
        .chain(
            self.status
                .map(|status| KeyValue::new(HTTP_RESPONSE_STATUS_CODE, i64::from(status.as_u16()))),
        )
        .chain(
            self.namespace
                .take()
                .map(|namespace| KeyValue::new("cache.store", namespace)),
        )
        .collect::<Vec<_>>();
        telemetry.requests.add(1, &attributes);
        telemetry.io.add(self.bytes, &attributes);
        telemetry
            .duration
            .record(self.started.elapsed().as_secs_f64(), &attributes);
    }
}

#[derive(Debug)]
pub(crate) struct Telemetry {
    requests: Counter<u64>,
    first_byte: Histogram<f64>,
    io: Counter<u64>,
    duration: Histogram<f64>,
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
            io: meter
                .u64_counter("cache.io")
                .with_unit("By")
                .with_description("Artifact bytes exchanged with clients")
                .build(),
            duration: seconds(
                HTTP_SERVER_REQUEST_DURATION,
                "Duration of HTTP server requests through the last byte or disconnect",
            ),
            meter,
        };
        Ok((logs, provider, Arc::new(telemetry)))
    }

    pub(crate) fn begin(self: &Arc<Self>, operation: Operation, route: MatchedPath) -> Transfer {
        Transfer {
            telemetry: Arc::clone(self),
            operation,
            route,
            namespace: None,
            started: Instant::now(),
            status: None,
            outcome: Outcome::Interrupted,
            bytes: 0,
        }
    }

    pub(crate) fn observe(&self, store: &Arc<Store>) {
        let gauge =
            |name: &'static str, description: &'static str, read: fn(&Store) -> io::Result<u64>| {
                let store = Arc::clone(store);
                _ = self
                    .meter
                    .u64_observable_gauge(name)
                    .with_unit("By")
                    .with_description(description)
                    .with_callback(move |observer| {
                        _ = read(&store).map(|bytes| observer.observe(bytes, &[]));
                    })
                    .build();
            };
        gauge(
            "cache.disk.usage",
            "Bytes the distinct files of every result take on disk",
            |store| Ok(store.usage()),
        );
        gauge(
            "cache.disk.limit",
            "Bytes the results may take before the least recently read ones go",
            Store::capacity,
        );
    }
}
