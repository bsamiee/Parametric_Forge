use std::net::{IpAddr, Ipv4Addr};
use std::num::NonZero;
use std::path::PathBuf;
use std::time::Duration;

use aws_s3_transfer::config::TargetThroughput;
use aws_s3_transfer::types::ByteSize;
use clap::builder::NonEmptyStringValueParser;
use clap::{Args, Parser};

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone, Args)]
pub(crate) struct S3Settings {
    #[arg(long = "s3-bucket-name", env = "S3_BUCKET_NAME", value_parser = NonEmptyStringValueParser::new())]
    pub(crate) bucket: String,
    #[arg(long = "s3-endpoint-url", env = "S3_ENDPOINT_URL", value_parser = parse_optional_http_url)]
    endpoint_url: Option<String>,
    #[arg(long = "aws-region", env = "AWS_REGION", value_parser = NonEmptyStringValueParser::new())]
    pub(crate) region: String,
    #[arg(long = "aws-access-key-id", env = "AWS_ACCESS_KEY_ID", value_parser = NonEmptyStringValueParser::new())]
    pub(crate) access_key_id: String,
    #[arg(long = "aws-secret-access-key", env = "AWS_SECRET_ACCESS_KEY", value_parser = NonEmptyStringValueParser::new())]
    pub(crate) secret_access_key: String,
    #[arg(long = "aws-session-token", env = "AWS_SESSION_TOKEN")]
    session_token: Option<String>,
    #[arg(long = "s3-timeout-secs", env = "S3_TIMEOUT_SECS", default_value = "300", value_parser = parse_secs)]
    pub(crate) timeout: Duration,
    #[arg(long = "s3-pool-idle-secs", env = "S3_POOL_IDLE_SECS", default_value = "90", value_parser = parse_secs)]
    pub(crate) pool_idle_timeout: Duration,
    #[arg(long = "s3-max-attempts", env = "S3_MAX_ATTEMPTS", default_value = "5")]
    pub(crate) max_attempts: NonZero<u32>,
    #[arg(long = "s3-initial-backoff-ms", env = "S3_INITIAL_BACKOFF_MS", default_value = "1000", value_parser = parse_millis)]
    pub(crate) initial_backoff: Duration,
    #[arg(long = "s3-part-bytes", env = "S3_PART_BYTES", value_parser = parse_bytes)]
    pub(crate) part_bytes: Option<ByteSize>,
    #[arg(long = "s3-throughput-gbps", env = "S3_THROUGHPUT_GBPS", value_parser = parse_throughput)]
    pub(crate) throughput: Option<TargetThroughput>,
}

impl S3Settings {
    pub(crate) fn endpoint_url(&self) -> Option<&str> {
        self.endpoint_url
            .as_deref()
            .filter(|value| !value.is_empty())
    }

    pub(crate) fn session_token(&self) -> Option<&str> {
        self.session_token
            .as_deref()
            .filter(|value| !value.is_empty())
    }
}

#[derive(Debug, Clone, Args)]
pub(crate) struct UploadSettings {
    #[arg(
        long = "upload-concurrency",
        env = "UPLOAD_CONCURRENCY",
        default_value = "16"
    )]
    pub(crate) concurrency: NonZero<usize>,
    #[arg(
        long = "upload-queue-capacity",
        env = "UPLOAD_QUEUE_CAPACITY",
        default_value = "512"
    )]
    pub(crate) queue_capacity: NonZero<usize>,
    #[arg(long = "upload-enqueue-timeout-secs", env = "UPLOAD_ENQUEUE_TIMEOUT_SECS", default_value = "5", value_parser = parse_secs)]
    pub(crate) enqueue_timeout: Duration,
}

#[derive(Debug, Clone, Parser)]
#[command(
    version,
    about = "Streaming remote artifact cache server with local NVMe LRU and S3-compatible backing store"
)]
pub(crate) struct Config {
    #[arg(long, env = "BIND_ADDRESS", default_value_t = Ipv4Addr::LOCALHOST.into())]
    pub(crate) bind_address: IpAddr,
    #[arg(long, env = "PORT", default_value_t = 3000)]
    pub(crate) port: u16,
    #[arg(long, env = "SERVICE_ACCESS_TOKEN", value_parser = NonEmptyStringValueParser::new())]
    pub(crate) service_access_token: String,
    #[arg(long, env = "CACHE_DIRECTORY")]
    pub(crate) cache_directory: PathBuf,
    #[arg(long, env = "MAX_DISK_BYTES", default_value_t = 150 << 30)]
    pub(crate) max_disk_bytes: u64,
    #[arg(long, env = "MAX_OBJECT_BYTES", default_value_t = 8 << 30)]
    pub(crate) max_object_bytes: u64,
    #[arg(long, env = "STREAM_BUFFER_BYTES", default_value = "524288")]
    pub(crate) stream_buffer_bytes: NonZero<usize>,
    #[arg(long = "shutdown-drain-secs", env = "SHUTDOWN_DRAIN_SECS", default_value = "120", value_parser = parse_secs)]
    pub(crate) shutdown_drain_timeout: Duration,
    #[command(flatten)]
    pub(crate) s3: S3Settings,
    #[command(flatten)]
    pub(crate) upload: UploadSettings,
}

// --- [OPERATIONS] ----------------------------------------------------------------------

fn parse_optional_http_url(raw: &str) -> Result<String, String> {
    if raw.is_empty() || raw.starts_with("http://") || raw.starts_with("https://") {
        Ok(raw.to_owned())
    } else {
        Err("must start with http:// or https://".to_owned())
    }
}

fn parse_bytes(raw: &str) -> Result<ByteSize, String> {
    raw.parse::<u64>()
        .map(ByteSize::new)
        .map_err(|error| error.to_string())
}

fn parse_throughput(raw: &str) -> Result<TargetThroughput, String> {
    raw.parse::<f64>()
        .map_err(|error| error.to_string())
        .and_then(|gbps| TargetThroughput::gbps(gbps).map_err(|error| error.to_string()))
}

fn parse_secs(raw: &str) -> Result<Duration, String> {
    raw.parse::<NonZero<u64>>()
        .map(|secs| Duration::from_secs(secs.get()))
        .map_err(|error| error.to_string())
}

fn parse_millis(raw: &str) -> Result<Duration, String> {
    raw.parse::<NonZero<u64>>()
        .map(|millis| Duration::from_millis(millis.get()))
        .map_err(|error| error.to_string())
}
