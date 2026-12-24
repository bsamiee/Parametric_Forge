use std::collections::HashMap;
use std::error::Error;
use std::fs::File;
use std::io;
use std::path::PathBuf;
use std::sync::{Arc, PoisonError, RwLock, RwLockWriteGuard};
use std::time::{Duration, Instant};

use aws_credential_types::Credentials;
use aws_s3_transfer::config::{ConcurrencyMode, RuntimeConfig};
use aws_s3_transfer::error::ErrorKind;
use aws_s3_transfer::io::InputStream;
use aws_sdk_s3::config::retry::RetryConfig;
use aws_sdk_s3::config::timeout::TimeoutConfig;
use aws_sdk_s3::config::{Region, RequestChecksumCalculation, ResponseChecksumValidation};
use aws_sdk_s3::error::ProvideErrorMetadata;
use aws_smithy_http_client::tls;
use aws_smithy_http_client::tls::rustls_provider::CryptoMode;
use bytes::Bytes;
use futures_util::future::OptionFuture;
use futures_util::stream::{self, Stream};
use tokio::time;

use crate::config::Config;
use crate::error::CacheError;
use crate::hash::CacheHash;

// --- [CONSTANTS] -----------------------------------------------------------------------

const DIGEST_METADATA: &str = "sha256";

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy)]
enum Presence {
    Listed,
    Uploaded(Instant),
    Missing,
}

#[derive(Debug, Default)]
struct Catalog {
    objects: HashMap<CacheHash, Presence>,
    complete: bool,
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
    pub(crate) fn new(settings: &Config) -> Result<Self, aws_s3_transfer::error::Error> {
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
            catalog: RwLock::default(),
        })
    }

    pub(crate) fn buffer_bytes(&self) -> u64 {
        self.transfers.metrics().memory().capacity_bytes()
    }

    // --- [CATALOG]

    pub(crate) fn may_hold(&self, hash: &CacheHash) -> bool {
        let catalog = self.catalog.read().unwrap_or_else(PoisonError::into_inner);
        catalog
            .objects
            .get(hash)
            .map_or(!catalog.complete, |held| !matches!(held, Presence::Missing))
    }

    pub(crate) async fn discover(self: Arc<Self>) {
        let started = Instant::now();
        let mut delay = Duration::from_secs(1);
        let listed = loop {
            match self.list().await {
                Ok(listed) => break listed,
                Err(error) => {
                    tracing::warn!(%error, "failed to index remote cache; retrying");
                    time::sleep(delay).await;
                    delay = (delay * 2).min(Duration::from_mins(1));
                }
            }
        };
        let mut catalog = self.catalog();
        for hash in listed {
            catalog.objects.entry(hash).or_insert(Presence::Listed);
        }
        catalog.complete = true;
        tracing::info!(
            entries = catalog.objects.len(),
            elapsed = ?started.elapsed(),
            "indexed remote cache"
        );
    }

    async fn list(&self) -> Result<Vec<CacheHash>, CacheError> {
        let mut pages = self
            .objects
            .list_objects_v2()
            .bucket(&self.bucket)
            .prefix(&self.prefix)
            .into_paginator()
            .send();
        let mut listed = Vec::new();
        let mut truncated = false;
        while let Some(page) = pages.try_next().await.map_err(service_error)? {
            truncated = page.is_truncated() == Some(true);
            listed.extend(page.contents().iter().filter_map(|object| {
                CacheHash::parse(object.key()?.strip_prefix(&self.prefix)?).ok()
            }));
        }
        (!truncated)
            .then_some(listed)
            .ok_or_else(|| undiscoverable("truncated object listing"))
    }

    fn failure<E>(&self, hash: &CacheHash, asked: Instant, error: E) -> CacheError
    where
        E: Error + ProvideErrorMetadata + Send + Sync + 'static,
    {
        match error.code() {
            Some("NoSuchKey" | "NotFound") => self.missing(hash, asked),
            _ => service_error(error),
        }
    }

    fn missing(&self, hash: &CacheHash, asked: Instant) -> CacheError {
        let mut catalog = self.catalog();
        match catalog.objects.get(hash) {
            Some(Presence::Uploaded(at)) if *at > asked => {}
            _ => {
                catalog.objects.insert(hash.clone(), Presence::Missing);
            }
        }
        CacheError::NotFound
    }

    fn catalog(&self) -> RwLockWriteGuard<'_, Catalog> {
        self.catalog.write().unwrap_or_else(PoisonError::into_inner)
    }

    // --- [TRANSFERS]

    pub(crate) async fn download(&self, hash: &CacheHash, target: File) -> Result<(), CacheError> {
        let asked = Instant::now();
        let transfer = self
            .transfers
            .download()
            .bucket(&self.bucket)
            .key(self.key(hash))
            .write_to_file(target)?;
        transfer.scheduling().set_priority(u8::MAX);
        match transfer.join().await {
            Ok(_) => Ok(()),
            Err(error) if matches!(error.code(), Some("NoSuchKey" | "NotFound")) => {
                Err(self.missing(hash, asked))
            }
            Err(error) => Err(CacheError::Remote(error)),
        }
    }

    pub(crate) async fn stream(
        &self,
        hash: &CacheHash,
    ) -> Result<(u64, impl Stream<Item = io::Result<Bytes>> + use<>), CacheError> {
        let asked = Instant::now();
        let object = self
            .objects
            .get_object()
            .bucket(&self.bucket)
            .key(self.key(hash))
            .send()
            .await
            .map_err(|error| self.failure(hash, asked, error))?;
        let size = object
            .content_length()
            .and_then(|length| u64::try_from(length).ok())
            .ok_or_else(|| undiscoverable("no content length"))?;
        let chunks = stream::try_unfold(object.body, |mut body| async move {
            let chunk = body.next().await.transpose()?;
            Ok(chunk.map(|chunk| (chunk, body)))
        });
        Ok((size, chunks))
    }

    pub(crate) async fn upload(
        &self,
        hash: &CacheHash,
        path: PathBuf,
        size: u64,
        digest: &str,
    ) -> Result<(), CacheError> {
        let body = InputStream::read_from().path(path).length(size).build()?;
        self.transfers
            .upload()
            .bucket(&self.bucket)
            .key(self.key(hash))
            .metadata(DIGEST_METADATA, digest)
            .body(body)
            .initiate()?
            .join()
            .await?;
        self.catalog()
            .objects
            .insert(hash.clone(), Presence::Uploaded(Instant::now()));
        Ok(())
    }

    pub(crate) async fn holds(&self, hash: &CacheHash, digest: &str) -> Result<bool, CacheError> {
        let asked = Instant::now();
        let request = self
            .objects
            .head_object()
            .bucket(&self.bucket)
            .key(self.key(hash));
        let answer = OptionFuture::from(self.may_hold(hash).then(|| request.send())).await;
        match answer.map(|answer| answer.map_err(|error| self.failure(hash, asked, error))) {
            None | Some(Err(CacheError::NotFound)) => Ok(false),
            Some(Err(error)) => Err(error),
            Some(Ok(object)) => Ok(object
                .metadata()
                .and_then(|metadata| metadata.get(DIGEST_METADATA))
                .is_some_and(|held| held == digest)),
        }
    }

    fn key(&self, hash: &CacheHash) -> String {
        format!("{}{hash}", self.prefix)
    }
}

// --- [OPERATIONS] ----------------------------------------------------------------------

fn undiscoverable(cause: &'static str) -> CacheError {
    aws_s3_transfer::error::Error::new(ErrorKind::ObjectNotDiscoverable, cause).into()
}

fn service_error(error: impl Error + Send + Sync + 'static) -> CacheError {
    aws_s3_transfer::error::Error::new(ErrorKind::ServiceError, error).into()
}
