use std::net::IpAddr;
use std::path::PathBuf;

use clap::Parser;
use clap::builder::NonEmptyStringValueParser;

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Parser)]
#[command(
    version,
    about = "Nx remote cache server storing each file of every result once"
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
}
