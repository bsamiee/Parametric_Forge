use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::num::NonZero;
use std::path::PathBuf;
use std::time::Duration;

use clap::{Args, Parser};

use crate::error::CacheError;

// --- [CONSTANTS] -----------------------------------------------------------------------

const DEFAULT_PORT: u16 = 3000;
const DEFAULT_MAX_DISK_BYTES: u64 = 150 * 1024 * 1024 * 1024;
const DEFAULT_MAX_OBJECT_BYTES: &str = "8589934592";
const DEFAULT_STREAM_BUFFER_BYTES: &str = "524288";
const DEFAULT_UPLOAD_PART_BYTES: &str = "67108864";
const MIN_MULTIPART_PART_BYTES: u64 = 5 * 1024 * 1024;
const DEFAULT_UPLOAD_CONCURRENCY: &str = "4";
const DEFAULT_UPLOAD_QUEUE_CAPACITY: &str = "512";
const DEFAULT_UPLOAD_ENQUEUE_TIMEOUT_SECS: &str = "5";
const DEFAULT_UPLOAD_MAX_ATTEMPTS: &str = "5";
const DEFAULT_UPLOAD_INITIAL_BACKOFF_MS: &str = "1000";
const DEFAULT_HEALTH_CACHE_SECS: &str = "30";
const DEFAULT_S3_TIMEOUT_SECS: &str = "300";
const DEFAULT_S3_POOL_IDLE_SECS: &str = "90";
const DEFAULT_SHUTDOWN_DRAIN_SECS: &str = "120";

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone, Args)]
pub(crate) struct S3Settings {
    #[arg(long = "s3-bucket-name", env = "S3_BUCKET_NAME", value_parser = parse_non_empty)]
    pub(crate) bucket: String,
    #[arg(long = "s3-endpoint-url", env = "S3_ENDPOINT_URL", value_parser = parse_optional_http_url)]
    endpoint_url: Option<String>,
    #[arg(long = "aws-region", env = "AWS_REGION", value_parser = parse_non_empty)]
    pub(crate) region: String,
    #[arg(long = "aws-access-key-id", env = "AWS_ACCESS_KEY_ID", value_parser = parse_non_empty)]
    pub(crate) access_key_id: String,
    #[arg(long = "aws-secret-access-key", env = "AWS_SECRET_ACCESS_KEY", value_parser = parse_non_empty)]
    pub(crate) secret_access_key: String,
    #[arg(long = "aws-session-token", env = "AWS_SESSION_TOKEN")]
    session_token: Option<String>,
    #[arg(long = "s3-timeout-secs", env = "S3_TIMEOUT_SECS", default_value = DEFAULT_S3_TIMEOUT_SECS, value_parser = parse_secs)]
    pub(crate) timeout: Duration,
    #[arg(long = "s3-pool-idle-secs", env = "S3_POOL_IDLE_SECS", default_value = DEFAULT_S3_POOL_IDLE_SECS, value_parser = parse_secs)]
    pub(crate) pool_idle_timeout: Duration,
    #[arg(long = "upload-part-bytes", env = "UPLOAD_PART_BYTES", default_value = DEFAULT_UPLOAD_PART_BYTES, value_parser = parse_part_bytes)]
    pub(crate) upload_part_bytes: u64,
    #[arg(long = "upload-max-attempts", env = "UPLOAD_MAX_ATTEMPTS", default_value = DEFAULT_UPLOAD_MAX_ATTEMPTS)]
    pub(crate) max_attempts: NonZero<u32>,
    #[arg(long = "upload-initial-backoff-ms", env = "UPLOAD_INITIAL_BACKOFF_MS", default_value = DEFAULT_UPLOAD_INITIAL_BACKOFF_MS, value_parser = parse_millis)]
    pub(crate) initial_backoff: Duration,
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
    #[arg(long = "upload-concurrency", env = "UPLOAD_CONCURRENCY", default_value = DEFAULT_UPLOAD_CONCURRENCY)]
    pub(crate) concurrency: NonZero<usize>,
    #[arg(long = "upload-queue-capacity", env = "UPLOAD_QUEUE_CAPACITY", default_value = DEFAULT_UPLOAD_QUEUE_CAPACITY)]
    pub(crate) queue_capacity: NonZero<usize>,
    #[arg(long = "upload-enqueue-timeout-secs", env = "UPLOAD_ENQUEUE_TIMEOUT_SECS", default_value = DEFAULT_UPLOAD_ENQUEUE_TIMEOUT_SECS, value_parser = parse_secs)]
    pub(crate) enqueue_timeout: Duration,
}

#[derive(Debug, Clone, Parser)]
#[command(
    version,
    about = "Streaming remote artifact cache server with local NVMe LRU and S3-compatible backing store"
)]
pub(crate) struct Config {
    #[arg(long, env = "BIND_ADDRESS", default_value_t = IpAddr::V4(Ipv4Addr::LOCALHOST))]
    bind_address: IpAddr,
    #[arg(long, env = "PORT", default_value_t = DEFAULT_PORT)]
    port: u16,
    #[arg(long = "service-access-token", env = "SERVICE_ACCESS_TOKEN", value_parser = parse_non_empty)]
    pub(crate) read_write_token: String,
    #[arg(long = "read-only-access-token", env = "READ_ONLY_ACCESS_TOKEN")]
    read_only_token: Option<String>,
    #[arg(long, env = "CACHE_DIR")]
    cache_dir: Option<PathBuf>,
    #[arg(long, env = "CACHE_DIRECTORY")]
    cache_directory: Option<PathBuf>,
    #[arg(long, env = "MAX_DISK_BYTES", default_value_t = DEFAULT_MAX_DISK_BYTES)]
    pub(crate) max_disk_bytes: u64,
    #[arg(long, env = "MAX_OBJECT_BYTES", default_value = DEFAULT_MAX_OBJECT_BYTES)]
    max_object_bytes: NonZero<u64>,
    #[arg(long, env = "STREAM_BUFFER_BYTES", default_value = DEFAULT_STREAM_BUFFER_BYTES)]
    pub(crate) stream_buffer_bytes: NonZero<usize>,
    #[arg(long = "health-cache-secs", env = "HEALTH_CACHE_SECS", default_value = DEFAULT_HEALTH_CACHE_SECS, value_parser = parse_secs)]
    pub(crate) health_cache_ttl: Duration,
    #[arg(long = "shutdown-drain-secs", env = "SHUTDOWN_DRAIN_SECS", default_value = DEFAULT_SHUTDOWN_DRAIN_SECS, value_parser = parse_secs)]
    pub(crate) shutdown_drain_timeout: Duration,
    #[command(flatten)]
    pub(crate) s3: S3Settings,
    #[command(flatten)]
    pub(crate) upload: UploadSettings,
}

impl Config {
    pub(crate) fn from_env() -> Result<Self, CacheError> {
        let parsed = Self::parse();
        _ = parsed.cache_dir()?;
        Ok(parsed)
    }

    pub(crate) const fn listen(&self) -> SocketAddr {
        SocketAddr::new(self.bind_address, self.port)
    }

    pub(crate) fn read_only_token(&self) -> Option<&str> {
        self.read_only_token
            .as_deref()
            .filter(|token| !token.is_empty())
    }

    pub(crate) fn cache_dir(&self) -> Result<PathBuf, CacheError> {
        self.cache_dir
            .clone()
            .or_else(|| self.cache_directory.clone())
            .ok_or(CacheError::Config {
                field: "CACHE_DIR",
                detail: "set CACHE_DIR or CACHE_DIRECTORY",
            })
    }

    pub(crate) const fn max_object_bytes(&self) -> u64 {
        let cap = self.max_object_bytes.get();
        if self.max_disk_bytes > 0 && self.max_disk_bytes < cap {
            self.max_disk_bytes
        } else {
            cap
        }
    }
}

// --- [OPERATIONS] ----------------------------------------------------------------------

fn parse_non_empty(raw: &str) -> Result<String, String> {
    if raw.is_empty() {
        Err("must not be empty".to_owned())
    } else {
        Ok(raw.to_owned())
    }
}

fn parse_optional_http_url(raw: &str) -> Result<String, String> {
    if raw.is_empty() || raw.starts_with("http://") || raw.starts_with("https://") {
        Ok(raw.to_owned())
    } else {
        Err("must start with http:// or https://".to_owned())
    }
}

fn parse_part_bytes(raw: &str) -> Result<u64, String> {
    let bytes = raw.parse::<u64>().map_err(|err| err.to_string())?;
    if bytes < MIN_MULTIPART_PART_BYTES {
        Err("must be at least 5 MiB".to_owned())
    } else {
        Ok(bytes)
    }
}

fn parse_secs(raw: &str) -> Result<Duration, String> {
    raw.parse::<NonZero<u64>>()
        .map(|secs| Duration::from_secs(secs.get()))
        .map_err(|err| err.to_string())
}

fn parse_millis(raw: &str) -> Result<Duration, String> {
    raw.parse::<NonZero<u64>>()
        .map(|millis| Duration::from_millis(millis.get()))
        .map_err(|err| err.to_string())
}
