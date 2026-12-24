use std::collections::HashMap;
use std::fs::File;
use std::io;
use std::iter;
use std::path::Path;
use std::pin::pin;
use std::sync::{Arc, PoisonError, RwLock, RwLockReadGuard, RwLockWriteGuard};
use std::time::{Duration, Instant};

use aws_credential_types::Credentials;
use aws_s3_transfer::config::{ConcurrencyMode, RuntimeConfig};
use aws_s3_transfer::error::ErrorKind;
use aws_s3_transfer::io::InputStream;
use aws_sdk_s3::config::retry::RetryConfig;
use aws_sdk_s3::config::timeout::TimeoutConfig;
use aws_sdk_s3::config::{Region, RequestChecksumCalculation, ResponseChecksumValidation};
use aws_sdk_s3::operation::get_object::GetObjectError;
use aws_sdk_s3::operation::head_object::HeadObjectError;
use aws_smithy_http_client::tls;
use aws_smithy_http_client::tls::rustls_provider::CryptoMode;
use bytes::Bytes;
use futures_util::future::OptionFuture;
use futures_util::stream::{self, Stream, StreamExt, TryStreamExt};
use tokio::sync::watch;
use tokio::task::JoinHandle;
use tokio::time;

use crate::config::S3Settings;
use crate::error::CacheError;
use crate::hash::{CacheHash, ContentDigest};

// --- [CONSTANTS] -----------------------------------------------------------------------

const DISCOVERY_BACKOFF: Duration = Duration::from_secs(1);
const MAX_DISCOVERY_BACKOFF: Duration = Duration::from_mins(1);
const DIGEST_METADATA: &str = "sha256";

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Phase {
    Discovering,
    Synced,
}

#[derive(Debug, Clone, Copy)]
enum Lookup {
    Unknown,
    Present(u64),
    Absent,
}

impl Lookup {
    const fn candidate(self) -> Result<Option<u64>, CacheError> {
        match self {
            Self::Absent => Err(CacheError::NotFound),
            Self::Present(revision) => Ok(Some(revision)),
            Self::Unknown => Ok(None),
        }
    }
}

#[derive(Debug)]
struct Catalog {
    phase: Phase,
    revision: u64,
    keys: HashMap<CacheHash, u64>,
}

impl Catalog {
    fn new() -> Self {
        Self {
            phase: Phase::Discovering,
            revision: 0,
            keys: HashMap::new(),
        }
    }

    fn lookup(&self, hash: &CacheHash) -> Lookup {
        match self.phase {
            Phase::Discovering => Lookup::Unknown,
            Phase::Synced => self
                .keys
                .get(hash)
                .copied()
                .map_or(Lookup::Absent, Lookup::Present),
        }
    }

    fn record(&mut self, hash: &CacheHash) {
        self.revision += 1;
        self.keys.insert(hash.clone(), self.revision);
    }

    fn forget(&mut self, hash: &CacheHash, revision: u64) {
        if self.phase == Phase::Synced && self.keys.get(hash) == Some(&revision) {
            self.keys.remove(hash);
        }
    }

    fn finish_discovery(&mut self, mut listed: HashMap<CacheHash, u64>) -> usize {
        listed.extend(self.keys.drain());
        self.keys = listed;
        self.phase = Phase::Synced;
        self.keys.len()
    }
}

// --- [SERVICES] ------------------------------------------------------------------------

#[derive(Debug)]
pub(crate) struct RemoteStore {
    bucket: String,
    prefix: String,
    objects: aws_sdk_s3::Client,
    transfers: aws_s3_transfer::Client,
    catalog: RwLock<Catalog>,
}

impl RemoteStore {
    pub(crate) fn new(settings: &S3Settings) -> Result<Self, aws_s3_transfer::error::Error> {
        let credentials = Credentials::new(
            settings.aws_access_key_id.clone(),
            settings.aws_secret_access_key.clone(),
            None,
            None,
            env!("CARGO_PKG_NAME"),
        );
        let http_client = aws_smithy_http_client::Builder::new()
            .tls_provider(tls::Provider::Rustls(CryptoMode::Ring))
            .build_https();
        let config = aws_sdk_s3::Config::builder()
            .behavior_version_latest()
            .http_client(http_client)
            .region(Region::new(settings.aws_region.clone()))
            .credentials_provider(credentials)
            .retry_config(RetryConfig::standard().with_max_attempts(5))
            .request_checksum_calculation(RequestChecksumCalculation::WhenRequired)
            .response_checksum_validation(ResponseChecksumValidation::WhenRequired)
            .timeout_config(
                TimeoutConfig::builder()
                    .operation_timeout(Duration::from_mins(5))
                    .build(),
            )
            .endpoint_url(&settings.s3_endpoint_url)
            .force_path_style(true)
            .build();
        let transfers = aws_s3_transfer::Config::builder()
            .s3_config(config.to_builder())
            .runtime_config(RuntimeConfig::multi_thread_tokio())
            .concurrency(ConcurrencyMode::TargetThroughput(
                settings.s3_throughput_gbps,
            ))
            .build()?;
        Ok(Self {
            bucket: settings.s3_bucket_name.clone(),
            prefix: settings.s3_prefix.clone(),
            objects: aws_sdk_s3::Client::from_conf(config),
            transfers: aws_s3_transfer::Client::new(transfers),
            catalog: RwLock::new(Catalog::new()),
        })
    }

    fn key(&self, hash: &CacheHash) -> String {
        format!("{}{}", self.prefix, hash.as_str())
    }

    pub(crate) fn may_hold(&self, hash: &CacheHash) -> bool {
        !matches!(self.lookup(hash), Lookup::Absent)
    }

    pub(crate) fn spawn_index(
        self: Arc<Self>,
        mut shutdown: watch::Receiver<bool>,
    ) -> JoinHandle<()> {
        tokio::spawn(async move {
            let started = Instant::now();
            let delays = iter::once(Duration::ZERO)
                .chain(iter::successors(Some(DISCOVERY_BACKOFF), |delay| {
                    Some(delay.saturating_mul(2).min(MAX_DISCOVERY_BACKOFF))
                }));
            let listed = async {
                let mut attempts = pin!(stream::iter(delays).filter_map(|delay| {
                    let remote = Arc::clone(&self);
                    async move {
                        OptionFuture::from((!delay.is_zero()).then(|| time::sleep(delay))).await;
                        remote
                            .list_keys()
                            .await
                            .inspect_err(|error| {
                                tracing::warn!(%error, "failed to index remote cache; retrying");
                            })
                            .ok()
                    }
                }));
                attempts.next().await
            };
            tokio::select! {
                biased;
                _ = shutdown.wait_for(|stopped| *stopped) => {}
                Some(listed) = listed => {
                    let entries = self.catalog_write().finish_discovery(listed);
                    tracing::info!(
                        entries,
                        elapsed_ms = u64::try_from(started.elapsed().as_millis()).unwrap_or(u64::MAX),
                        "indexed remote cache"
                    );
                }
            }
        })
    }

    pub(crate) async fn download(&self, hash: &CacheHash, target: File) -> Result<(), CacheError> {
        let seen = self.lookup(hash).candidate()?;
        let transfer = self
            .transfers
            .download()
            .bucket(&self.bucket)
            .key(self.key(hash))
            .write_to_file(target)?;
        transfer.scheduling().set_priority(u8::MAX);
        match transfer.join().await {
            Ok(_) => {
                _ = seen.is_none().then(|| self.catalog_write().record(hash));
                Ok(())
            }
            Err(error) if matches!(error.code(), Some("NoSuchKey" | "NotFound")) => {
                self.forget(hash, seen);
                Err(CacheError::NotFound)
            }
            Err(error) => Err(CacheError::Remote(error)),
        }
    }

    pub(crate) async fn stream(
        &self,
        hash: &CacheHash,
    ) -> Result<(u64, impl Stream<Item = io::Result<Bytes>> + use<>), CacheError> {
        let seen = self.lookup(hash).candidate()?;
        let object = self
            .objects
            .get_object()
            .bucket(&self.bucket)
            .key(self.key(hash))
            .send()
            .await
            .map_err(|error| match error.as_service_error() {
                Some(GetObjectError::NoSuchKey(_)) => {
                    self.forget(hash, seen);
                    CacheError::NotFound
                }
                _ => aws_s3_transfer::error::Error::new(ErrorKind::ServiceError, error).into(),
            })?;
        _ = seen.is_none().then(|| self.catalog_write().record(hash));
        let size = object
            .content_length()
            .and_then(|length| u64::try_from(length).ok())
            .ok_or_else(|| {
                aws_s3_transfer::error::Error::new(
                    ErrorKind::ObjectNotDiscoverable,
                    "no content length",
                )
            })?;
        let chunks = stream::try_unfold(object.body, |mut body| async move {
            let chunk = body.next().await.transpose()?;
            Ok(chunk.map(|chunk| (chunk, body)))
        });
        Ok((size, chunks))
    }

    pub(crate) async fn upload(
        &self,
        hash: &CacheHash,
        path: &Path,
        size: u64,
        digest: ContentDigest,
    ) -> Result<(), CacheError> {
        let body = InputStream::read_from().path(path).length(size).build()?;
        self.transfers
            .upload()
            .bucket(&self.bucket)
            .key(self.key(hash))
            .metadata(DIGEST_METADATA, digest.to_string())
            .body(body)
            .initiate()?
            .join()
            .await
            .map_err(CacheError::Remote)?;
        self.catalog_write().record(hash);
        Ok(())
    }

    pub(crate) async fn holds(
        &self,
        hash: &CacheHash,
        size: u64,
        digest: ContentDigest,
    ) -> Result<bool, CacheError> {
        match self.lookup(hash).candidate() {
            Err(_) => Ok(false),
            Ok(seen) => match self
                .objects
                .head_object()
                .bucket(&self.bucket)
                .key(self.key(hash))
                .send()
                .await
            {
                Ok(object)
                    if object
                        .content_length()
                        .and_then(|length| u64::try_from(length).ok())
                        == Some(size)
                        && object
                            .metadata()
                            .and_then(|metadata| metadata.get(DIGEST_METADATA))
                            .is_some_and(|remote| digest.matches_hex(remote)) =>
                {
                    self.catalog_write().record(hash);
                    Ok(true)
                }
                Ok(_) => Ok(false),
                Err(error)
                    if error
                        .as_service_error()
                        .is_some_and(HeadObjectError::is_not_found) =>
                {
                    self.forget(hash, seen);
                    Ok(false)
                }
                Err(error) => {
                    Err(aws_s3_transfer::error::Error::new(ErrorKind::ServiceError, error).into())
                }
            },
        }
    }

    async fn list_keys(&self) -> Result<HashMap<CacheHash, u64>, CacheError> {
        let mut pages = self
            .objects
            .list_objects_v2()
            .bucket(&self.bucket)
            .prefix(&self.prefix)
            .into_paginator()
            .send();
        let (keys, truncated) = stream::poll_fn(move |context| pages.poll_next(context))
            .try_fold((HashMap::new(), false), |(mut keys, _), page| async move {
                keys.extend(
                    page.contents()
                        .iter()
                        .filter_map(|object| {
                            CacheHash::parse(object.key()?.strip_prefix(&self.prefix)?).ok()
                        })
                        .map(|hash| (hash, 0)),
                );
                Ok((keys, page.is_truncated().unwrap_or(false)))
            })
            .await
            .map_err(|error| aws_s3_transfer::error::Error::new(ErrorKind::ServiceError, error))?;
        (!truncated).then_some(keys).ok_or_else(|| {
            aws_s3_transfer::error::Error::new(
                ErrorKind::ObjectNotDiscoverable,
                "truncated object listing",
            )
            .into()
        })
    }

    fn lookup(&self, hash: &CacheHash) -> Lookup {
        self.catalog_read().lookup(hash)
    }

    fn forget(&self, hash: &CacheHash, seen: Option<u64>) {
        _ = seen.map(|revision| self.catalog_write().forget(hash, revision));
    }

    fn catalog_read(&self) -> RwLockReadGuard<'_, Catalog> {
        self.catalog.read().unwrap_or_else(PoisonError::into_inner)
    }

    fn catalog_write(&self) -> RwLockWriteGuard<'_, Catalog> {
        self.catalog.write().unwrap_or_else(PoisonError::into_inner)
    }
}
