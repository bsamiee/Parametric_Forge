use std::path::Path;
use std::sync::Mutex;
use std::time::Duration;

use tokio::time::Instant;

use aws_credential_types::Credentials;
use aws_sdk_s3::config::timeout::TimeoutConfig;
use aws_sdk_s3::config::{
    Region, RequestChecksumCalculation, ResponseChecksumValidation, SharedHttpClient,
};
use aws_sdk_s3::operation::get_object::GetObjectError;
use aws_sdk_s3::primitives::{ByteStream, Length};
use aws_sdk_s3::types::{CompletedMultipartUpload, CompletedPart};
use aws_sdk_s3::{Client, Config as S3Config};
use aws_smithy_http_client::tls::rustls_provider::CryptoMode;
use aws_smithy_http_client::{Builder as HttpClientBuilder, tls};
use futures_util::stream::{self, StreamExt, TryStreamExt};

use crate::config::{S3Settings, UploadSettings};
use crate::error::CacheError;
use crate::hash::CacheHash;

// --- [MODELS] --------------------------------------------------------------------------

pub(crate) struct RemoteObject {
    pub(crate) body: ByteStream,
    pub(crate) content_length: Option<u64>,
}

#[derive(Debug, Clone, Copy)]
struct CachedHealth {
    checked_at: Instant,
    healthy: bool,
}

// --- [SERVICES] ------------------------------------------------------------------------

#[derive(Debug)]
pub(crate) struct RemoteStore {
    client: Client,
    bucket: String,
    upload_part_bytes: u64,
    stream_buffer_bytes: usize,
    health_cache_ttl: Duration,
    health_cache: Mutex<Option<CachedHealth>>,
}

impl RemoteStore {
    pub(crate) fn new(settings: &S3Settings) -> Self {
        let credentials = Credentials::new(
            settings.access_key_id.clone(),
            settings.secret_access_key.clone(),
            settings.session_token.clone(),
            None,
            "nx-cache",
        );
        let builder = S3Config::builder()
            .behavior_version_latest()
            .http_client(https_client(settings.pool_idle_timeout))
            .region(Region::new(settings.region.clone()))
            .credentials_provider(credentials)
            .request_checksum_calculation(RequestChecksumCalculation::WhenRequired)
            .response_checksum_validation(ResponseChecksumValidation::WhenRequired)
            .timeout_config(
                TimeoutConfig::builder()
                    .operation_timeout(settings.timeout)
                    .build(),
            );
        let builder = match &settings.endpoint_url {
            Some(endpoint) => builder.endpoint_url(endpoint).force_path_style(true),
            None => builder,
        };
        Self {
            client: Client::from_conf(builder.build()),
            bucket: settings.bucket.clone(),
            upload_part_bytes: settings.upload_part_bytes,
            stream_buffer_bytes: settings.stream_buffer_bytes,
            health_cache_ttl: settings.health_cache_ttl,
            health_cache: Mutex::new(None),
        }
    }

    pub(crate) async fn get(&self, hash: &CacheHash) -> Result<RemoteObject, CacheError> {
        let output = self
            .client
            .get_object()
            .bucket(&self.bucket)
            .key(hash.as_str())
            .send()
            .await
            .map_err(|err| match err.into_service_error() {
                GetObjectError::NoSuchKey(_) => CacheError::NotFound,
                other => CacheError::Remote {
                    operation: "get_object",
                    detail: other.to_string(),
                },
            })?;
        let content_length = output
            .content_length()
            .and_then(|len| u64::try_from(len).ok());
        Ok(RemoteObject {
            body: output.body,
            content_length,
        })
    }

    pub(crate) async fn upload_with_retry(
        &self,
        hash: &CacheHash,
        path: &Path,
        size: u64,
        retry: &UploadSettings,
    ) -> Result<(), CacheError> {
        let part_concurrency = retry.concurrency.get();
        let outcome = stream::iter(1..=retry.max_attempts)
            .map(Ok::<_, ()>)
            .try_fold(None::<CacheError>, |_, attempt| async move {
                match self.upload_once(hash, path, size, part_concurrency).await {
                    Ok(()) => Err(()),
                    Err(err) => {
                        tracing::warn!(
                            hash = %hash,
                            attempt,
                            max_attempts = retry.max_attempts,
                            error = %err,
                            "remote upload attempt failed"
                        );
                        if attempt < retry.max_attempts {
                            let shift = attempt.saturating_sub(1).min(10);
                            let delay = retry.initial_backoff.saturating_mul(1_u32 << shift);
                            tokio::time::sleep(delay).await;
                        }
                        Ok(Some(err))
                    }
                }
            })
            .await;

        match outcome {
            Err(()) | Ok(None) => Ok(()),
            Ok(Some(err)) => Err(err),
        }
    }

    pub(crate) async fn check_health(&self) -> bool {
        let cached = self
            .health_cache
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .filter(|entry| entry.checked_at.elapsed() < self.health_cache_ttl);

        if let Some(entry) = cached {
            return entry.healthy;
        }

        let healthy = match self.client.head_bucket().bucket(&self.bucket).send().await {
            Ok(_) => true,
            Err(err) => {
                tracing::warn!(bucket = %self.bucket, error = %err, "remote bucket health check failed");
                false
            }
        };

        *self
            .health_cache
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(CachedHealth {
            checked_at: Instant::now(),
            healthy,
        });
        healthy
    }

    async fn upload_once(
        &self,
        hash: &CacheHash,
        path: &Path,
        size: u64,
        part_concurrency: usize,
    ) -> Result<(), CacheError> {
        if size <= self.upload_part_bytes {
            self.upload_single(hash, path, size).await
        } else {
            self.upload_multipart(hash, path, size, part_concurrency)
                .await
        }
    }

    async fn upload_single(
        &self,
        hash: &CacheHash,
        path: &Path,
        size: u64,
    ) -> Result<(), CacheError> {
        let body = ByteStream::read_from()
            .path(path)
            .buffer_size(self.stream_buffer_bytes)
            .build()
            .await
            .map_err(|err| CacheError::Remote {
                operation: "open_upload_stream",
                detail: err.to_string(),
            })?;
        let request = self
            .client
            .put_object()
            .bucket(&self.bucket)
            .key(hash.as_str())
            .body(body);
        let request = match i64::try_from(size) {
            Ok(length) => request.content_length(length),
            Err(_) => request,
        };
        request
            .send()
            .await
            .map(|_| ())
            .map_err(|err| CacheError::Remote {
                operation: "put_object",
                detail: err.to_string(),
            })
    }

    async fn upload_multipart(
        &self,
        hash: &CacheHash,
        path: &Path,
        size: u64,
        part_concurrency: usize,
    ) -> Result<(), CacheError> {
        let created = self
            .client
            .create_multipart_upload()
            .bucket(&self.bucket)
            .key(hash.as_str())
            .send()
            .await
            .map_err(|err| CacheError::Remote {
                operation: "create_multipart_upload",
                detail: err.to_string(),
            })?;
        let upload_id = created.upload_id().ok_or_else(|| CacheError::Remote {
            operation: "create_multipart_upload",
            detail: "missing upload_id".to_owned(),
        })?;

        let part_count = size.div_ceil(self.upload_part_bytes);
        let parts_result = stream::iter(0..part_count)
            .map(|index| {
                let offset = index.saturating_mul(self.upload_part_bytes);
                let length = size.saturating_sub(offset).min(self.upload_part_bytes);
                let part_number =
                    i32::try_from(index.saturating_add(1)).map_err(|_| CacheError::Remote {
                        operation: "upload_part",
                        detail: "multipart part number overflow".to_owned(),
                    });
                async move {
                    let part_number = part_number?;
                    let body = ByteStream::read_from()
                        .path(path)
                        .offset(offset)
                        .length(Length::Exact(length))
                        .buffer_size(self.stream_buffer_bytes)
                        .build()
                        .await
                        .map_err(|err| CacheError::Remote {
                            operation: "open_multipart_slice",
                            detail: err.to_string(),
                        })?;
                    let uploaded = self
                        .client
                        .upload_part()
                        .bucket(&self.bucket)
                        .key(hash.as_str())
                        .upload_id(upload_id)
                        .part_number(part_number)
                        .body(body)
                        .send()
                        .await
                        .map_err(|err| CacheError::Remote {
                            operation: "upload_part",
                            detail: err.to_string(),
                        })?;
                    Ok(CompletedPart::builder()
                        .part_number(part_number)
                        .set_e_tag(uploaded.e_tag().map(str::to_owned))
                        .build())
                }
            })
            .buffer_unordered(part_concurrency)
            .try_collect::<Vec<_>>()
            .await;

        let mut parts = match parts_result {
            Ok(parts) => parts,
            Err(err) => {
                _ = self
                    .client
                    .abort_multipart_upload()
                    .bucket(&self.bucket)
                    .key(hash.as_str())
                    .upload_id(upload_id)
                    .send()
                    .await;
                return Err(err);
            }
        };
        parts.sort_by_key(|part| part.part_number().unwrap_or(0));

        let manifest = CompletedMultipartUpload::builder()
            .set_parts(Some(parts))
            .build();
        self.client
            .complete_multipart_upload()
            .bucket(&self.bucket)
            .key(hash.as_str())
            .upload_id(upload_id)
            .multipart_upload(manifest)
            .send()
            .await
            .map(|_| ())
            .map_err(|err| CacheError::Remote {
                operation: "complete_multipart_upload",
                detail: err.to_string(),
            })
    }
}

// --- [OPERATIONS] ----------------------------------------------------------------------

fn https_client(pool_idle_timeout: Duration) -> SharedHttpClient {
    HttpClientBuilder::new()
        .tls_provider(tls::Provider::Rustls(CryptoMode::Ring))
        .pool_idle_timeout(pool_idle_timeout)
        .build_https()
}
