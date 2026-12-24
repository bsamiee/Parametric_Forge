use std::collections::{HashMap, HashSet};
use std::error::Error;
use std::fs::File;
use std::io;
use std::iter;
use std::path::Path;
use std::pin::pin;
use std::sync::{Arc, PoisonError, RwLock, RwLockWriteGuard};
use std::time::{Duration, Instant};

use aws_credential_types::Credentials;
use aws_s3_transfer::config::{ConcurrencyMode, MemoryBudgetConfig, MemoryConfig, RuntimeConfig};
use aws_s3_transfer::error::ErrorKind;
use aws_s3_transfer::io::InputStream;
use aws_s3_transfer::memory::BufferPool;
use aws_s3_transfer::types::ByteSize;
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
use tokio::task::{self, JoinHandle};
use tokio::time;

use crate::Shutdown;
use crate::config::S3Settings;
use crate::disk::effective_memory;
use crate::error::CacheError;
use crate::hash::{CacheHash, ContentDigest, md5_file, parse_md5_etag};

// --- [CONSTANTS] -----------------------------------------------------------------------

const DISCOVERY_BACKOFF: Duration = Duration::from_secs(1);
const MAX_DISCOVERY_BACKOFF: Duration = Duration::from_mins(1);
const DIGEST_METADATA: &str = "sha256";

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy)]
pub(crate) enum Origin {
    Accepted(ContentDigest),
    Recovered(Option<ContentDigest>),
}

impl Origin {
    pub(crate) async fn digest(
        &mut self,
        path: &Path,
        size: u64,
    ) -> Result<ContentDigest, CacheError> {
        match *self {
            Self::Accepted(digest) | Self::Recovered(Some(digest)) => Ok(digest),
            Self::Recovered(None) => {
                let path = path.to_path_buf();
                let digest = task::spawn_blocking(move || ContentDigest::file(&path, size))
                    .await?
                    .map_err(CacheError::Disk)?;
                *self = Self::Recovered(Some(digest));
                Ok(digest)
            }
        }
    }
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
enum CatalogState {
    Discovering(HashMap<CacheHash, Option<u64>>),
    Synced {
        keys: HashMap<CacheHash, u64>,
        startup_tags: HashMap<CacheHash, (u64, [u8; 16])>,
    },
}

#[derive(Debug)]
struct Catalog {
    revision: u64,
    state: CatalogState,
}

impl Catalog {
    fn new() -> Self {
        Self {
            revision: 0,
            state: CatalogState::Discovering(HashMap::new()),
        }
    }

    fn lookup(&self, hash: &CacheHash) -> Lookup {
        match &self.state {
            CatalogState::Discovering(overlay) => match overlay.get(hash) {
                None => Lookup::Unknown,
                Some(None) => Lookup::Absent,
                Some(Some(revision)) => Lookup::Present(*revision),
            },
            CatalogState::Synced { keys, .. } => keys
                .get(hash)
                .copied()
                .map_or(Lookup::Absent, Lookup::Present),
        }
    }

    fn take_startup_tag(&mut self, hash: &CacheHash) -> Option<(u64, [u8; 16])> {
        match &mut self.state {
            CatalogState::Synced { keys, startup_tags } if keys.get(hash) == Some(&0) => {
                let tag = startup_tags.remove(hash);
                _ = startup_tags
                    .is_empty()
                    .then(|| startup_tags.shrink_to_fit());
                tag
            }
            _ => None,
        }
    }

    fn record(&mut self, hash: &CacheHash) {
        self.revision += 1;
        match &mut self.state {
            CatalogState::Discovering(overlay) => {
                overlay.insert(hash.clone(), Some(self.revision));
            }
            CatalogState::Synced { keys, startup_tags } => {
                keys.insert(hash.clone(), self.revision);
                startup_tags.remove(hash);
            }
        }
    }

    fn forget(&mut self, hash: &CacheHash, seen: Option<u64>) {
        match &mut self.state {
            CatalogState::Discovering(overlay) => {
                if overlay.get(hash).copied().flatten() == seen {
                    overlay.insert(hash.clone(), None);
                }
            }
            CatalogState::Synced { keys, startup_tags } => {
                let expected = seen.unwrap_or(0);
                if keys.get(hash) == Some(&expected) {
                    keys.remove(hash);
                    startup_tags.remove(hash);
                }
            }
        }
    }

    fn finish_discovery(
        &mut self,
        mut listed: HashMap<CacheHash, u64>,
        mut startup_tags: HashMap<CacheHash, (u64, [u8; 16])>,
    ) -> usize {
        if let CatalogState::Discovering(overlay) = &mut self.state {
            for (hash, change) in overlay.drain() {
                startup_tags.remove(&hash);
                match change {
                    Some(revision) => {
                        listed.insert(hash, revision);
                    }
                    None => {
                        listed.remove(&hash);
                    }
                }
            }
            let count = listed.len();
            self.state = CatalogState::Synced {
                keys: listed,
                startup_tags,
            };
            count
        } else {
            listed.len()
        }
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
    discovery_settled: watch::Sender<bool>,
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
        let memory = effective_memory();
        let scale = u64::from(
            (1_u32..=64)
                .find(|&scale| f64::from(scale) >= settings.s3_throughput_gbps.as_gbps())
                .unwrap_or(64),
        );
        let budget = scale
            .saturating_mul(ByteSize::mib(256).as_u64())
            .min(memory / 4)
            .max(ByteSize::mib(16).as_u64().min(memory / 2))
            .max(ByteSize::mib(8).as_u64());
        let pool = BufferPool::builder()
            .memory_budget(MemoryBudgetConfig::Limit(ByteSize::new(budget)))
            .build()
            .map_err(|error| aws_s3_transfer::error::Error::new(ErrorKind::InputInvalid, error))?;
        let transfers = aws_s3_transfer::Config::builder()
            .s3_config(config.to_builder())
            .runtime_config(RuntimeConfig::multi_thread_tokio())
            .concurrency(ConcurrencyMode::TargetThroughput(
                settings.s3_throughput_gbps,
            ))
            .memory(MemoryConfig::Explicit(pool))
            .build()?;
        let (discovery_settled, _) = watch::channel(false);
        Ok(Self {
            bucket: settings.s3_bucket_name.clone(),
            prefix: settings.s3_prefix.clone(),
            objects: aws_sdk_s3::Client::from_conf(config),
            transfers: aws_s3_transfer::Client::new(transfers),
            catalog: RwLock::new(Catalog::new()),
            discovery_settled,
        })
    }

    fn key(&self, hash: &CacheHash) -> String {
        format!("{}{}", self.prefix, hash.as_str())
    }

    pub(crate) fn may_hold(&self, hash: &CacheHash) -> bool {
        !matches!(self.lookup(hash), Lookup::Absent)
    }

    pub(crate) async fn wait_initial_discovery(
        &self,
        shutdown: &mut watch::Receiver<Shutdown>,
    ) -> bool {
        let mut settled = self.discovery_settled.subscribe();
        tokio::select! {
            biased;
            _ = shutdown.wait_for(|state| *state >= Shutdown::Draining) => false,
            _ = settled.wait_for(|done| *done) => true,
        }
    }

    pub(crate) fn spawn_index(
        self: Arc<Self>,
        pending: HashSet<CacheHash>,
        mut shutdown: watch::Receiver<Shutdown>,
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
                    let pending = &pending;
                    async move {
                        OptionFuture::from((!delay.is_zero()).then(|| time::sleep(delay))).await;
                        remote
                            .list_keys(pending)
                            .await
                            .inspect_err(|error| {
                                _ = remote.discovery_settled.send_replace(true);
                                tracing::warn!(%error, "failed to index remote cache; retrying");
                            })
                            .ok()
                    }
                }));
                attempts.next().await
            };
            tokio::select! {
                biased;
                _ = shutdown.wait_for(|state| *state >= Shutdown::Draining) => {}
                Some((keys, startup_tags)) = listed => {
                    let entries = self.catalog_write().finish_discovery(keys, startup_tags);
                    tracing::info!(
                        entries,
                        elapsed_ms = u64::try_from(started.elapsed().as_millis()).unwrap_or(u64::MAX),
                        "indexed remote cache"
                    );
                }
            }
            _ = self.discovery_settled.send_replace(true);
        })
    }

    pub(crate) async fn download(
        &self,
        hash: &CacheHash,
        target: File,
        shutdown: &mut watch::Receiver<Shutdown>,
    ) -> Result<(), CacheError> {
        let seen = self.lookup(hash).candidate()?;
        (*shutdown.borrow() < Shutdown::Closing)
            .then_some(())
            .ok_or(CacheError::Closing)?;
        let transfer = self
            .transfers
            .download()
            .bucket(&self.bucket)
            .key(self.key(hash))
            .write_to_file(target)?;
        transfer.scheduling().set_priority(u8::MAX);
        tokio::select! {
            biased;
            _ = shutdown.wait_for(|state| *state >= Shutdown::Closing) => Err(CacheError::Closing),
            outcome = transfer.join() => match outcome {
                Ok(_) => {
                    _ = seen
                        .is_none_or(|revision| revision == 0)
                        .then(|| self.catalog_write().record(hash));
                    Ok(())
                }
                Err(error) if matches!(error.code(), Some("NoSuchKey" | "NotFound")) => {
                    self.catalog_write().forget(hash, seen);
                    Err(CacheError::NotFound)
                }
                Err(error) => Err(CacheError::Remote(error)),
            },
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
                    self.catalog_write().forget(hash, seen);
                    CacheError::NotFound
                }
                _ => service_error(error),
            })?;
        let size = object
            .content_length()
            .and_then(|length| u64::try_from(length).ok())
            .ok_or_else(|| {
                aws_s3_transfer::error::Error::new(
                    ErrorKind::ObjectNotDiscoverable,
                    "no content length",
                )
            })?;
        _ = seen
            .is_none_or(|revision| revision == 0)
            .then(|| self.catalog_write().record(hash));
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
        path: &Path,
        size: u64,
        origin: &mut Origin,
    ) -> Result<bool, CacheError> {
        match self.lookup(hash) {
            Lookup::Absent => Ok(false),
            Lookup::Present(0) if matches!(origin, Origin::Recovered(_)) => {
                let tag = self.catalog_write().take_startup_tag(hash);
                if let Some((remote_size, remote_md5)) = tag
                    && remote_size == size
                    && local_md5(path, size).await? == remote_md5
                {
                    Ok(true)
                } else {
                    self.head_matches(hash, path, size, origin, Some(0)).await
                }
            }
            Lookup::Present(revision) => {
                self.head_matches(hash, path, size, origin, Some(revision))
                    .await
            }
            Lookup::Unknown => self.head_matches(hash, path, size, origin, None).await,
        }
    }

    async fn head_matches(
        &self,
        hash: &CacheHash,
        path: &Path,
        size: u64,
        origin: &mut Origin,
        seen: Option<u64>,
    ) -> Result<bool, CacheError> {
        match self
            .objects
            .head_object()
            .bucket(&self.bucket)
            .key(self.key(hash))
            .send()
            .await
        {
            Ok(object) => {
                self.catalog_write().record(hash);
                let sized = object
                    .content_length()
                    .and_then(|length| u64::try_from(length).ok())
                    == Some(size);
                match (
                    sized,
                    object
                        .metadata()
                        .and_then(|metadata| metadata.get(DIGEST_METADATA)),
                    object.e_tag().and_then(parse_md5_etag),
                ) {
                    (true, Some(remote_sha), _) => {
                        Ok(origin.digest(path, size).await?.matches_hex(remote_sha))
                    }
                    (true, None, Some(remote_md5)) => {
                        Ok(local_md5(path, size).await? == remote_md5)
                    }
                    _ => Ok(false),
                }
            }
            Err(error)
                if error
                    .as_service_error()
                    .is_some_and(HeadObjectError::is_not_found) =>
            {
                self.catalog_write().forget(hash, seen);
                Ok(false)
            }
            Err(error) => Err(service_error(error)),
        }
    }

    async fn list_keys(
        &self,
        pending: &HashSet<CacheHash>,
    ) -> Result<(HashMap<CacheHash, u64>, HashMap<CacheHash, (u64, [u8; 16])>), CacheError> {
        let mut pages = self
            .objects
            .list_objects_v2()
            .bucket(&self.bucket)
            .prefix(&self.prefix)
            .into_paginator()
            .send();
        let (keys, startup_tags, truncated) =
            stream::poll_fn(move |context| pages.poll_next(context))
                .try_fold(
                    (HashMap::new(), HashMap::with_capacity(pending.len()), false),
                    |(mut keys, mut startup_tags, _), page| async move {
                        page.contents().iter().for_each(|object| {
                            if let Some(hash) = object
                                .key()
                                .and_then(|key| key.strip_prefix(&self.prefix))
                                .and_then(|raw| CacheHash::parse(raw).ok())
                            {
                                if pending.contains(&hash)
                                    && let Some(size) =
                                        object.size().and_then(|size| u64::try_from(size).ok())
                                    && let Some(md5) = object.e_tag().and_then(parse_md5_etag)
                                {
                                    startup_tags.insert(hash.clone(), (size, md5));
                                }
                                keys.insert(hash, 0);
                            }
                        });
                        Ok((keys, startup_tags, page.is_truncated().unwrap_or(false)))
                    },
                )
                .await
                .map_err(service_error)?;
        (!truncated).then_some((keys, startup_tags)).ok_or_else(|| {
            aws_s3_transfer::error::Error::new(
                ErrorKind::ObjectNotDiscoverable,
                "truncated object listing",
            )
            .into()
        })
    }

    fn lookup(&self, hash: &CacheHash) -> Lookup {
        self.catalog
            .read()
            .unwrap_or_else(PoisonError::into_inner)
            .lookup(hash)
    }

    fn catalog_write(&self) -> RwLockWriteGuard<'_, Catalog> {
        self.catalog.write().unwrap_or_else(PoisonError::into_inner)
    }
}

// --- [OPERATIONS] ----------------------------------------------------------------------

async fn local_md5(path: &Path, size: u64) -> Result<[u8; 16], CacheError> {
    let path = path.to_path_buf();
    task::spawn_blocking(move || md5_file(&path, size))
        .await?
        .map_err(CacheError::Disk)
}

fn service_error(error: impl Error + Send + Sync + 'static) -> CacheError {
    aws_s3_transfer::error::Error::new(ErrorKind::ServiceError, error).into()
}
