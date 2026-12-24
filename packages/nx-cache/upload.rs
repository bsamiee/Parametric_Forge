use std::io;
use std::sync::Arc;
use std::time::Duration;

use futures_util::future::OptionFuture;
use futures_util::stream::{self, StreamExt, TryStreamExt};
use tokio::sync::{mpsc, watch};
use tokio::task::{self, JoinHandle};
use tokio::time;

use crate::disk::Reservation;
use crate::error::CacheError;
use crate::hash::ContentDigest;
use crate::remote::RemoteStore;
use crate::telemetry::{Operation, Outcome, Telemetry, Transfer};

// --- [CONSTANTS] -----------------------------------------------------------------------

const UPLOAD_CONCURRENCY: usize = 16;
const MAX_UPLOAD_RETRIES: u32 = 5;
const RETRY_BACKOFF: Duration = Duration::from_secs(1);

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug)]
struct UploadJob {
    object: Reservation,
    size: u64,
    digest: Option<ContentDigest>,
    transfer: Transfer,
}

impl UploadJob {
    #[tracing::instrument(skip_all, fields(hash = %self.object.hash()))]
    async fn run(mut self, remote: Arc<RemoteStore>, shutdown: watch::Receiver<bool>) {
        let outcome = match self.resolve_digest().await {
            Ok(digest) => self.transfer_with_retries(&remote, digest, shutdown).await,
            Err(error) => Err(error),
        };
        match outcome {
            Ok((outcome, bytes)) => self.transfer.complete(outcome, bytes),
            Err(error) => {
                OptionFuture::from(
                    error
                        .is_local_corrupt()
                        .then(|| self.object.discard_corrupt()),
                )
                .await;
                self.transfer.fail(&error);
            }
        }
    }

    async fn resolve_digest(&self) -> Result<ContentDigest, CacheError> {
        if let Some(digest) = self.digest {
            Ok(digest)
        } else {
            let path = self.object.path();
            let size = self.size;
            task::spawn_blocking(move || ContentDigest::file(&path, size))
                .await?
                .map_err(CacheError::Disk)
        }
    }

    async fn transfer_with_retries(
        &self,
        remote: &RemoteStore,
        digest: ContentDigest,
        shutdown: watch::Receiver<bool>,
    ) -> Result<(Outcome, u64), CacheError> {
        let outcome = stream::iter(0..=MAX_UPLOAD_RETRIES)
            .map(Ok::<_, Result<(Outcome, u64), CacheError>>)
            .try_fold(shutdown, |mut shutdown, attempt| async move {
                let result = {
                    let _active = self.transfer.activate();
                    self.persist(remote, digest).await
                };
                match result {
                    Ok(sent) => Err(Ok(sent)),
                    Err(error) if error.is_local_corrupt() => Err(Err(error)),
                    Err(error) if error.is_io() && !self.object.intact(self.size).await => {
                        Err(Err(CacheError::Disk(io::Error::from(
                            io::ErrorKind::InvalidData,
                        ))))
                    }
                    Err(error) if error.is_retryable() && *shutdown.borrow() => {
                        Err(Err(CacheError::Closing))
                    }
                    Err(error) if error.is_retryable() && attempt < MAX_UPLOAD_RETRIES => {
                        let delay = RETRY_BACKOFF.saturating_mul(1_u32 << attempt);
                        self.transfer.retry();
                        tracing::warn!(%error, attempt = attempt + 1, "retrying remote upload");
                        let stopped = tokio::select! {
                            biased;
                            _ = shutdown.wait_for(|stopped| *stopped) => true,
                            () = time::sleep(delay) => false,
                        };
                        (!stopped)
                            .then_some(shutdown)
                            .ok_or(Err(CacheError::Closing))
                    }
                    Err(error) => Err(Err(error)),
                }
            })
            .await;
        match outcome {
            Err(finished) => finished,
            Ok(_) => Err(CacheError::Closing),
        }
    }

    async fn persist(
        &self,
        remote: &RemoteStore,
        digest: ContentDigest,
    ) -> Result<(Outcome, u64), CacheError> {
        let hash = self.object.hash();
        let sent = if remote.holds(hash, self.size, digest).await? {
            (Outcome::Present, 0)
        } else {
            remote
                .upload(hash, &self.object.path(), self.size, digest)
                .await?;
            (Outcome::Stored, self.size)
        };
        self.object.mark_persisted().await.map(|()| sent)
    }
}

// --- [SERVICES] ------------------------------------------------------------------------

#[derive(Debug, Clone)]
pub(crate) struct UploadQueue {
    jobs: mpsc::UnboundedSender<UploadJob>,
    telemetry: Arc<Telemetry>,
}

impl UploadQueue {
    pub(crate) fn spawn(
        remote: Arc<RemoteStore>,
        telemetry: Arc<Telemetry>,
        unfinished: Vec<(Reservation, u64)>,
        shutdown: watch::Receiver<bool>,
    ) -> (Self, JoinHandle<()>) {
        let (jobs, mut accepted) = mpsc::unbounded_channel::<UploadJob>();
        let worker = stream::poll_fn(move |context| accepted.poll_recv(context))
            .for_each_concurrent(UPLOAD_CONCURRENCY, move |job| {
                job.run(Arc::clone(&remote), shutdown.clone())
            });
        let queue = Self { jobs, telemetry };
        for (object, size) in unfinished {
            _ = queue.enqueue(object, size, None);
        }
        (queue, tokio::spawn(worker))
    }

    pub(crate) fn enqueue(
        &self,
        object: Reservation,
        size: u64,
        digest: Option<ContentDigest>,
    ) -> Result<(), CacheError> {
        self.jobs
            .send(UploadJob {
                object,
                size,
                digest,
                transfer: self.telemetry.begin(Operation::Upload),
            })
            .map_err(|mut rejected| {
                rejected.0.transfer.fail(&CacheError::Closing);
                CacheError::Closing
            })
    }
}
