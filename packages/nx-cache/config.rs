use std::net::IpAddr;
use std::path::PathBuf;

use aws_s3_transfer::config::TargetThroughput;
use clap::Parser;
use clap::builder::NonEmptyStringValueParser;

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Parser)]
#[command(
    version,
    about = "Streaming remote artifact cache server with local NVMe LRU and S3-compatible backing store"
)]
pub(crate) struct Config {
    #[arg(long, env)]
    pub(crate) bind_address: IpAddr,
    #[arg(long, env)]
    pub(crate) port: u16,
    #[arg(long, env, value_parser = NonEmptyStringValueParser::new())]
    pub(crate) service_access_token: String,
    #[arg(long, env)]
    pub(crate) cache_directory: PathBuf,
    #[arg(long, env, value_parser = NonEmptyStringValueParser::new())]
    pub(crate) s3_bucket_name: String,
    #[arg(long, env, default_value = "")]
    pub(crate) s3_prefix: String,
    #[arg(long, env, value_parser = NonEmptyStringValueParser::new())]
    pub(crate) s3_endpoint_url: String,
    #[arg(long, env, value_parser = parse_throughput)]
    pub(crate) s3_throughput_gbps: TargetThroughput,
    #[arg(long, env, value_parser = NonEmptyStringValueParser::new())]
    pub(crate) aws_region: String,
    #[arg(long, env, value_parser = NonEmptyStringValueParser::new())]
    pub(crate) aws_access_key_id: String,
    #[arg(long, env, value_parser = NonEmptyStringValueParser::new())]
    pub(crate) aws_secret_access_key: String,
}

// --- [OPERATIONS] ----------------------------------------------------------------------

fn parse_throughput(raw: &str) -> Result<TargetThroughput, String> {
    raw.parse::<f64>()
        .map_err(|error| error.to_string())
        .and_then(|gbps| TargetThroughput::gbps(gbps).map_err(|error| error.to_string()))
}
