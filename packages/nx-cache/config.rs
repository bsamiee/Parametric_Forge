use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::num::NonZero;
use std::path::PathBuf;
use std::time::Duration;

use clap::Parser;

use crate::error::CacheError;

// --- [CONSTANTS] -----------------------------------------------------------------------

const DEFAULT_PORT: u16 = 3000;
const DEFAULT_MAX_DISK_BYTES: u64 = 150 * 1024 * 1024 * 1024;
const DEFAULT_STREAM_BUFFER_BYTES: usize = 64 * 1024;
const DEFAULT_UPLOAD_PART_BYTES: u64 = 64 * 1024 * 1024;
const MIN_MULTIPART_PART_BYTES: u64 = 5 * 1024 * 1024;
const DEFAULT_UPLOAD_CONCURRENCY: usize = 4;
const DEFAULT_UPLOAD_QUEUE_CAPACITY: usize = 512;
const DEFAULT_UPLOAD_ENQUEUE_TIMEOUT_SECS: u64 = 5;
const DEFAULT_UPLOAD_MAX_ATTEMPTS: u32 = 5;
const DEFAULT_UPLOAD_INITIAL_BACKOFF_MS: u64 = 1000;
const DEFAULT_EVICT_SWEEP_SECS: u64 = 60;
const DEFAULT_HEALTH_CACHE_SECS: u64 = 30;
const DEFAULT_S3_TIMEOUT_SECS: u64 = 300;
const DEFAULT_S3_POOL_IDLE_SECS: u64 = 15;
const DEFAULT_SHUTDOWN_DRAIN_SECS: u64 = 120;

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Clone, Parser)]
#[command(
    version,
    about = "Streaming remote artifact cache server with local NVMe LRU and S3-compatible backing store"
)]
pub(crate) struct RawConfig {
    #[arg(long, env = "BIND_ADDRESS", default_value_t = IpAddr::V4(Ipv4Addr::LOCALHOST))]
    bind_address: IpAddr,
    #[arg(long, env = "PORT", default_value_t = DEFAULT_PORT)]
    port: u16,
    #[arg(long, env = "SERVICE_ACCESS_TOKEN")]
    service_access_token: String,
    #[arg(long, env = "READ_ONLY_ACCESS_TOKEN")]
    read_only_access_token: Option<String>,
    #[arg(long, env = "CACHE_DIR")]
    cache_dir: Option<PathBuf>,
    #[arg(long, env = "CACHE_DIRECTORY")]
    cache_directory: Option<PathBuf>,
    #[arg(long, env = "MAX_DISK_BYTES", default_value_t = DEFAULT_MAX_DISK_BYTES)]
    max_disk_bytes: u64,
    #[arg(long, env = "STREAM_BUFFER_BYTES", default_value_t = DEFAULT_STREAM_BUFFER_BYTES)]
    stream_buffer_bytes: usize,
    #[arg(long, env = "S3_BUCKET_NAME")]
    s3_bucket_name: String,
    #[arg(long, env = "S3_ENDPOINT_URL")]
    s3_endpoint_url: Option<String>,
    #[arg(long, env = "AWS_REGION")]
    aws_region: String,
    #[arg(long, env = "AWS_ACCESS_KEY_ID")]
    aws_access_key_id: String,
    #[arg(long, env = "AWS_SECRET_ACCESS_KEY")]
    aws_secret_access_key: String,
    #[arg(long, env = "AWS_SESSION_TOKEN")]
    aws_session_token: Option<String>,
    #[arg(long, env = "S3_TIMEOUT_SECS", default_value_t = DEFAULT_S3_TIMEOUT_SECS)]
    s3_timeout_secs: u64,
    #[arg(long, env = "S3_POOL_IDLE_SECS", default_value_t = DEFAULT_S3_POOL_IDLE_SECS)]
    s3_pool_idle_secs: u64,
    #[arg(long, env = "UPLOAD_PART_BYTES", default_value_t = DEFAULT_UPLOAD_PART_BYTES)]
    upload_part_bytes: u64,
    #[arg(long, env = "UPLOAD_CONCURRENCY", default_value_t = DEFAULT_UPLOAD_CONCURRENCY)]
    upload_concurrency: usize,
    #[arg(long, env = "UPLOAD_QUEUE_CAPACITY", default_value_t = DEFAULT_UPLOAD_QUEUE_CAPACITY)]
    upload_queue_capacity: usize,
    #[arg(long, env = "UPLOAD_ENQUEUE_TIMEOUT_SECS", default_value_t = DEFAULT_UPLOAD_ENQUEUE_TIMEOUT_SECS)]
    upload_enqueue_timeout_secs: u64,
    #[arg(long, env = "UPLOAD_MAX_ATTEMPTS", default_value_t = DEFAULT_UPLOAD_MAX_ATTEMPTS)]
    upload_max_attempts: u32,
    #[arg(long, env = "UPLOAD_INITIAL_BACKOFF_MS", default_value_t = DEFAULT_UPLOAD_INITIAL_BACKOFF_MS)]
    upload_initial_backoff_ms: u64,
    #[arg(long, env = "EVICT_SWEEP_SECS", default_value_t = DEFAULT_EVICT_SWEEP_SECS)]
    evict_sweep_secs: u64,
    #[arg(long, env = "HEALTH_CACHE_SECS", default_value_t = DEFAULT_HEALTH_CACHE_SECS)]
    health_cache_secs: u64,
    #[arg(long, env = "SHUTDOWN_DRAIN_SECS", default_value_t = DEFAULT_SHUTDOWN_DRAIN_SECS)]
    shutdown_drain_secs: u64,
}

#[derive(Debug, Clone)]
pub(crate) struct S3Settings {
    pub(crate) bucket: String,
    pub(crate) endpoint_url: Option<String>,
    pub(crate) region: String,
    pub(crate) access_key_id: String,
    pub(crate) secret_access_key: String,
    pub(crate) session_token: Option<String>,
    pub(crate) timeout: Duration,
    pub(crate) pool_idle_timeout: Duration,
    pub(crate) upload_part_bytes: u64,
    pub(crate) stream_buffer_bytes: usize,
    pub(crate) health_cache_ttl: Duration,
}

#[derive(Debug, Clone)]
pub(crate) struct UploadSettings {
    pub(crate) concurrency: NonZero<usize>,
    pub(crate) queue_capacity: NonZero<usize>,
    pub(crate) enqueue_timeout: Duration,
    pub(crate) max_attempts: u32,
    pub(crate) initial_backoff: Duration,
}

#[derive(Debug, Clone)]
pub(crate) struct Config {
    pub(crate) listen: SocketAddr,
    pub(crate) read_write_token: String,
    pub(crate) read_only_token: Option<String>,
    pub(crate) cache_dir: PathBuf,
    pub(crate) max_disk_bytes: u64,
    pub(crate) stream_buffer_bytes: usize,
    pub(crate) evict_sweep: Duration,
    pub(crate) shutdown_drain_timeout: Duration,
    pub(crate) s3: S3Settings,
    pub(crate) upload: UploadSettings,
}

impl Config {
    pub(crate) fn from_env() -> Result<Self, CacheError> {
        Self::try_from(RawConfig::parse())
    }
}

impl TryFrom<RawConfig> for Config {
    type Error = CacheError;

    fn try_from(raw: RawConfig) -> Result<Self, Self::Error> {
        let non_empty = |field: &'static str, value: String| {
            (!value.is_empty())
                .then_some(value)
                .ok_or(CacheError::Config {
                    field,
                    detail: "must not be empty",
                })
        };
        let non_zero = |field: &'static str, value: usize| {
            NonZero::new(value).ok_or(CacheError::Config {
                field,
                detail: "must be greater than zero",
            })
        };

        let read_write_token = non_empty("SERVICE_ACCESS_TOKEN", raw.service_access_token)?;
        let read_only_token = raw.read_only_access_token.filter(|token| !token.is_empty());
        let bucket = non_empty("S3_BUCKET_NAME", raw.s3_bucket_name)?;
        let region = non_empty("AWS_REGION", raw.aws_region)?;
        let access_key_id = non_empty("AWS_ACCESS_KEY_ID", raw.aws_access_key_id)?;
        let secret_access_key = non_empty("AWS_SECRET_ACCESS_KEY", raw.aws_secret_access_key)?;
        let endpoint_url = raw
            .s3_endpoint_url
            .filter(|url| !url.is_empty())
            .map(|url| {
                (url.starts_with("http://") || url.starts_with("https://"))
                    .then_some(url)
                    .ok_or(CacheError::Config {
                        field: "S3_ENDPOINT_URL",
                        detail: "must start with http:// or https://",
                    })
            })
            .transpose()?;
        let cache_dir = raw
            .cache_dir
            .or(raw.cache_directory)
            .ok_or(CacheError::Config {
                field: "CACHE_DIR",
                detail: "set CACHE_DIR or CACHE_DIRECTORY",
            })?;
        let stream_buffer_bytes = non_zero("STREAM_BUFFER_BYTES", raw.stream_buffer_bytes)?.get();
        let upload_part_bytes = (raw.upload_part_bytes >= MIN_MULTIPART_PART_BYTES)
            .then_some(raw.upload_part_bytes)
            .ok_or(CacheError::Config {
                field: "UPLOAD_PART_BYTES",
                detail: "must be at least 5 MiB",
            })?;
        let concurrency = non_zero("UPLOAD_CONCURRENCY", raw.upload_concurrency)?;
        let queue_capacity = non_zero("UPLOAD_QUEUE_CAPACITY", raw.upload_queue_capacity)?;
        let max_attempts = (raw.upload_max_attempts > 0)
            .then_some(raw.upload_max_attempts)
            .ok_or(CacheError::Config {
                field: "UPLOAD_MAX_ATTEMPTS",
                detail: "must be greater than zero",
            })?;

        Ok(Self {
            listen: SocketAddr::new(raw.bind_address, raw.port),
            read_write_token,
            read_only_token,
            cache_dir,
            max_disk_bytes: raw.max_disk_bytes,
            stream_buffer_bytes,
            evict_sweep: Duration::from_secs(raw.evict_sweep_secs.max(1)),
            shutdown_drain_timeout: Duration::from_secs(raw.shutdown_drain_secs.max(1)),
            s3: S3Settings {
                bucket,
                endpoint_url,
                region,
                access_key_id,
                secret_access_key,
                session_token: raw.aws_session_token.filter(|token| !token.is_empty()),
                timeout: Duration::from_secs(raw.s3_timeout_secs.max(1)),
                pool_idle_timeout: Duration::from_secs(raw.s3_pool_idle_secs.max(1)),
                upload_part_bytes,
                stream_buffer_bytes,
                health_cache_ttl: Duration::from_secs(raw.health_cache_secs.max(1)),
            },
            upload: UploadSettings {
                concurrency,
                queue_capacity,
                enqueue_timeout: Duration::from_secs(raw.upload_enqueue_timeout_secs.max(1)),
                max_attempts,
                initial_backoff: Duration::from_millis(raw.upload_initial_backoff_ms.max(1)),
            },
        })
    }
}
