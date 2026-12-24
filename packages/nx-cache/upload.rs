use std::io;
use std::ops::ControlFlow;
use std::pin::pin;
use std::sync::Arc;
use std::time::Duration;

use futures_util::future::{self, OptionFuture};
use futures_util::stream::{self, StreamExt};
use tokio::sync::{mpsc, watch};
use tokio::task::JoinHandle;
use tokio::time;

use crate::Shutdown;
use crate::disk::Reservation;
use crate::error::CacheError;
use crate::remote::{Origin, RemoteStore};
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
    origin: Origin,
    transfer: Transfer,
}

impl UploadJob {
    #[tracing::instrument(skip_all, fields(hash = %self.object.hash()))]
    async fn run(mut self, remote: Arc<RemoteStore>, mut shutdown: watch::Receiver<Shutdown>) {
        let ready = match self.origin {
            Origin::Recovered(_) => remote.wait_initial_discovery(&mut shutdown).await,
            Origin::Accepted(_) => true,
        };
        let outcome = if ready {
            self.transfer_with_retries(&remote, shutdown).await
        } else {
            Err(CacheError::Closing)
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

    async fn transfer_with_retries(
        &mut self,
        remote: &RemoteStore,
        shutdown: watch::Receiver<Shutdown>,
    ) -> Result<(Outcome, u64), CacheError> {
        let attempts = pin!(stream::unfold(
            Some((self, 0_u32, shutdown)),
            |state| async move {
                let (job, attempt, mut shutdown) = state?;
                let outcome = match job.persist(remote).await {
                    Ok(sent) => ControlFlow::Break(Ok(sent)),
                    Err(error) if error.is_local_corrupt() => ControlFlow::Break(Err(error)),
                    Err(error) if error.is_io() && job.object.is_corrupt(job.size).await => {
                        ControlFlow::Break(Err(CacheError::Disk(io::Error::from(
                            io::ErrorKind::InvalidData,
                        ))))
                    }
                    Err(error)
                        if error.is_retryable() && *shutdown.borrow() >= Shutdown::Draining =>
                    {
                        ControlFlow::Break(Err(CacheError::Closing))
                    }
                    Err(error) if error.is_retryable() && attempt < MAX_UPLOAD_RETRIES => {
                        let delay = RETRY_BACKOFF.saturating_mul(1_u32 << attempt);
                        job.transfer.retry();
                        tracing::warn!(%error, attempt = attempt + 1, "retrying remote upload");
                        tokio::select! {
                            biased;
                            _ = shutdown.wait_for(|state| *state >= Shutdown::Draining) => {
                                ControlFlow::Break(Err(CacheError::Closing))
                            }
                            () = time::sleep(delay) => ControlFlow::Continue(attempt + 1),
                        }
                    }
                    Err(error) => ControlFlow::Break(Err(error)),
                };
                match outcome {
                    ControlFlow::Continue(next) => Some((None, Some((job, next, shutdown)))),
                    ControlFlow::Break(done) => Some((Some(done), None)),
                }
            },
        ));
        attempts
            .filter_map(future::ready)
            .next()
            .await
            .unwrap_or(Err(CacheError::Closing))
    }

    async fn persist(&mut self, remote: &RemoteStore) -> Result<(Outcome, u64), CacheError> {
        let hash = self.object.hash();
        let path = self.object.path();
        let sent = if remote
            .holds(hash, &path, self.size, &mut self.origin)
            .await?
        {
            (Outcome::Present, 0)
        } else {
            let digest = self.origin.digest(&path, self.size).await?;
            remote.upload(hash, &path, self.size, digest).await?;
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
        shutdown: watch::Receiver<Shutdown>,
    ) -> (Self, JoinHandle<()>) {
        let (jobs, mut accepted) = mpsc::unbounded_channel::<UploadJob>();
        let worker = stream::poll_fn(move |context| accepted.poll_recv(context))
            .for_each_concurrent(UPLOAD_CONCURRENCY, move |job| {
                job.run(Arc::clone(&remote), shutdown.clone())
            });
        let queue = Self { jobs, telemetry };
        for (object, size) in unfinished {
            _ = queue.enqueue(object, size, Origin::Recovered(None));
        }
        (queue, tokio::spawn(worker))
    }

    pub(crate) fn enqueue(
        &self,
        object: Reservation,
        size: u64,
        origin: Origin,
    ) -> Result<(), CacheError> {
        self.jobs
            .send(UploadJob {
                object,
                size,
                origin,
                transfer: self.telemetry.begin(Operation::Upload),
            })
            .map_err(|mut rejected| {
                rejected.0.transfer.fail(&CacheError::Closing);
                CacheError::Closing
            })
    }
}
