use std::fs::File;
use std::io;
use std::path::Path;

use aws_credential_types::Credentials;
use aws_s3_transfer::Client as TransferClient;
use aws_s3_transfer::config::{ConcurrencyMode, PartSize, RuntimeConfig};
use aws_s3_transfer::error::{Error as TransferError, ErrorKind};
use aws_s3_transfer::io::InputStream;
use aws_sdk_s3::config::retry::RetryConfig;
use aws_sdk_s3::config::timeout::TimeoutConfig;
use aws_sdk_s3::config::{Region, RequestChecksumCalculation, ResponseChecksumValidation};
use aws_sdk_s3::operation::get_object::GetObjectError;
use aws_sdk_s3::operation::head_object::HeadObjectError;
use aws_sdk_s3::{Client, Config as S3Config};
use aws_smithy_http_client::tls::rustls_provider::CryptoMode;
use aws_smithy_http_client::{Builder as HttpClientBuilder, tls};
use bytes::Bytes;
use futures_util::stream::{self, Stream};

use crate::config::S3Settings;
use crate::error::CacheError;
use crate::hash::CacheHash;

// --- [SERVICES] ------------------------------------------------------------------------

#[derive(Debug)]
pub(crate) struct RemoteStore {
    bucket: String,
    objects: Client,
    transfers: TransferClient,
}

impl RemoteStore {
    pub(crate) fn new(settings: &S3Settings) -> Result<Self, TransferError> {
        let credentials = Credentials::new(
            settings.access_key_id.clone(),
            settings.secret_access_key.clone(),
            settings.session_token().map(str::to_owned),
            None,
            env!("CARGO_PKG_NAME"),
        );
        let http_client = HttpClientBuilder::new()
            .tls_provider(tls::Provider::Rustls(CryptoMode::Ring))
            .pool_idle_timeout(settings.pool_idle_timeout)
            .build_https();
        let builder = S3Config::builder()
            .behavior_version_latest()
            .http_client(http_client)
            .region(Region::new(settings.region.clone()))
            .credentials_provider(credentials)
            .retry_config(
                RetryConfig::standard()
                    .with_max_attempts(settings.max_attempts.get())
                    .with_initial_backoff(settings.initial_backoff),
            )
            .request_checksum_calculation(RequestChecksumCalculation::WhenRequired)
            .response_checksum_validation(ResponseChecksumValidation::WhenRequired)
            .timeout_config(
                TimeoutConfig::builder()
                    .operation_timeout(settings.timeout)
                    .build(),
            );
        let config = match settings.endpoint_url() {
            Some(endpoint) => builder.endpoint_url(endpoint).force_path_style(true),
            None => builder,
        }
        .build();
        let transfers = aws_s3_transfer::Config::builder()
            .s3_config(config.to_builder())
            .runtime_config(RuntimeConfig::multi_thread_tokio())
            .concurrency(
                settings
                    .throughput
                    .map_or(ConcurrencyMode::Auto, ConcurrencyMode::TargetThroughput),
            )
            .part_size(settings.part_bytes.map_or(PartSize::Auto, PartSize::Target))
            .build()?;
        Ok(Self {
            bucket: settings.bucket.clone(),
            objects: Client::from_conf(config),
            transfers: TransferClient::new(transfers),
        })
    }

    pub(crate) async fn download(&self, hash: &CacheHash, target: File) -> Result<(), CacheError> {
        let transfer = self
            .transfers
            .download()
            .bucket(&self.bucket)
            .key(hash.as_str())
            .write_to_file(target)?;
        transfer.scheduling().set_priority(u8::MAX);
        transfer
            .join()
            .await
            .map(drop)
            .map_err(|error| match error.code() {
                Some("NoSuchKey") => CacheError::NotFound,
                _ => CacheError::Remote(error),
            })
    }

    pub(crate) async fn stream(
        &self,
        hash: &CacheHash,
    ) -> Result<(u64, impl Stream<Item = io::Result<Bytes>> + use<>), CacheError> {
        let object = self
            .objects
            .get_object()
            .bucket(&self.bucket)
            .key(hash.as_str())
            .send()
            .await
            .map_err(|error| match error.as_service_error() {
                Some(GetObjectError::NoSuchKey(_)) => CacheError::NotFound,
                _ => TransferError::new(ErrorKind::ServiceError, error).into(),
            })?;
        let size = object
            .content_length()
            .map(i64::cast_unsigned)
            .ok_or_else(|| {
                TransferError::new(ErrorKind::ObjectNotDiscoverable, "no content length")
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
    ) -> Result<(), CacheError> {
        let body = InputStream::read_from().path(path).length(size).build()?;
        self.transfers
            .upload()
            .bucket(&self.bucket)
            .key(hash.as_str())
            .body(body)
            .initiate()?
            .join()
            .await
            .map(drop)
            .map_err(CacheError::Remote)
    }

    pub(crate) async fn holds(&self, hash: &CacheHash, size: u64) -> Result<bool, CacheError> {
        let found = self
            .objects
            .head_object()
            .bucket(&self.bucket)
            .key(hash.as_str())
            .send()
            .await;
        match found {
            Ok(object) => Ok(object.content_length().map(i64::cast_unsigned) == Some(size)),
            Err(error)
                if error
                    .as_service_error()
                    .is_some_and(HeadObjectError::is_not_found) =>
            {
                Ok(false)
            }
            Err(error) => Err(TransferError::new(ErrorKind::ServiceError, error).into()),
        }
    }
}
