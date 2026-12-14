use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use futures_util::stream::{self, StreamExt};
use tokio::sync::mpsc;
use tokio::task::JoinHandle;

use crate::config::UploadSettings;
use crate::disk::PinGuard;
use crate::hash::CacheHash;
use crate::metrics::Metrics;
use crate::remote::RemoteStore;

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug)]
pub(crate) struct UploadJob {
    hash: CacheHash,
    path: PathBuf,
    size: u64,
    pin: PinGuard,
}

impl UploadJob {
    pub(crate) const fn new(hash: CacheHash, path: PathBuf, size: u64, pin: PinGuard) -> Self {
        Self {
            hash,
            path,
            size,
            pin,
        }
    }
}

#[derive(Debug)]
struct DepthGuard {
    counter: Arc<AtomicUsize>,
}

impl DepthGuard {
    fn acquire(counter: &Arc<AtomicUsize>) -> Self {
        counter.fetch_add(1, Ordering::Relaxed);
        Self {
            counter: Arc::clone(counter),
        }
    }
}

impl Drop for DepthGuard {
    fn drop(&mut self) {
        self.counter.fetch_sub(1, Ordering::Relaxed);
    }
}

// --- [SERVICES] ------------------------------------------------------------------------

#[derive(Debug, Clone)]
pub(crate) struct UploadQueue {
    sender: mpsc::Sender<(UploadJob, DepthGuard)>,
    depth: Arc<AtomicUsize>,
    metrics: Arc<Metrics>,
    enqueue_timeout: Duration,
}

impl UploadQueue {
    pub(crate) fn spawn(
        remote: Arc<RemoteStore>,
        metrics: Arc<Metrics>,
        settings: UploadSettings,
    ) -> (Self, JoinHandle<()>) {
        let (sender, receiver) = mpsc::channel(settings.queue_capacity.get());
        let depth = Arc::new(AtomicUsize::new(0));
        let enqueue_timeout = settings.enqueue_timeout;
        let concurrency = settings.concurrency.get();
        let worker_metrics = Arc::clone(&metrics);
        let worker = tokio::spawn(async move {
            stream::unfold(receiver, |mut rx| async move {
                rx.recv()
                    .await
                    .map(|item: (UploadJob, DepthGuard)| (item, rx))
            })
            .for_each_concurrent(concurrency, |(job, depth_guard)| {
                let remote = Arc::clone(&remote);
                let metrics = Arc::clone(&worker_metrics);
                let retry = settings.clone();
                async move {
                    let UploadJob {
                        hash,
                        path,
                        size,
                        pin,
                    } = job;
                    match remote.upload_with_retry(&hash, &path, size, &retry).await {
                        Ok(()) => {
                            tracing::debug!(
                                hash = %hash,
                                size,
                                "uploaded artifact to remote store"
                            );
                        }
                        Err(err) => {
                            metrics.record_upload_failure();
                            tracing::error!(
                                hash = %hash,
                                size,
                                error = %err,
                                "exhausted remote upload retries; artifact remains cached locally"
                            );
                        }
                    }
                    drop(pin);
                    drop(depth_guard);
                }
            })
            .await;
        });

        (
            Self {
                sender,
                depth,
                metrics,
                enqueue_timeout,
            },
            worker,
        )
    }

    pub(crate) fn depth(&self) -> usize {
        self.depth.load(Ordering::Relaxed)
    }

    pub(crate) fn depth_handle(&self) -> Arc<AtomicUsize> {
        Arc::clone(&self.depth)
    }

    pub(crate) async fn enqueue(&self, job: UploadJob) {
        let hash = job.hash.clone();
        let guard = DepthGuard::acquire(&self.depth);
        match tokio::time::timeout(self.enqueue_timeout, self.sender.send((job, guard))).await {
            Ok(Ok(())) => {}
            Ok(Err(_)) => {
                self.metrics.record_upload_failure();
                tracing::warn!(hash = %hash, "upload queue closed; skipping remote persistence");
            }
            Err(_) => {
                self.metrics.record_upload_failure();
                tracing::warn!(
                    hash = %hash,
                    "upload queue saturated; artifact cached locally without remote upload"
                );
            }
        }
    }
}
