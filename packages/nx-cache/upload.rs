use std::sync::Arc;
use std::time::Duration;

use futures_util::stream::{self, PollNext, StreamExt};
use tokio::sync::mpsc;
use tokio::task::JoinHandle;
use tokio::time;

use crate::config::UploadSettings;
use crate::disk::Reservation;
use crate::remote::RemoteStore;
use crate::telemetry::{Operation, Outcome, Telemetry, Transfer};

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug)]
struct UploadJob {
    object: Reservation,
    size: u64,
    unfinished: bool,
    transfer: Transfer,
}

impl UploadJob {
    #[tracing::instrument(skip_all, fields(hash = %self.object.hash()))]
    async fn run(mut self, remote: Arc<RemoteStore>) {
        let hash = self.object.hash();
        let persisted = async {
            let outcome = if self.unfinished && remote.holds(hash, self.size).await? {
                Outcome::Present
            } else {
                remote.upload(hash, &self.object.path(), self.size).await?;
                Outcome::Stored
            };
            self.object.mark_persisted().await.map(|()| outcome)
        }
        .await;
        match persisted {
            Ok(outcome @ Outcome::Stored) => self.transfer.complete(outcome, self.size),
            Ok(outcome) => self.transfer.complete(outcome, 0),
            Err(error) => self.transfer.fail(&error),
        }
    }
}

// --- [SERVICES] ------------------------------------------------------------------------

#[derive(Debug, Clone)]
pub(crate) struct UploadQueue {
    sender: mpsc::Sender<UploadJob>,
    telemetry: Arc<Telemetry>,
    enqueue_timeout: Duration,
}

impl UploadQueue {
    pub(crate) fn spawn(
        remote: Arc<RemoteStore>,
        telemetry: Arc<Telemetry>,
        settings: &UploadSettings,
        unfinished: Vec<(Reservation, u64)>,
    ) -> (Self, JoinHandle<()>) {
        let (sender, mut receiver) = mpsc::channel(settings.queue_capacity.get());
        let accepted = stream::poll_fn(move |context| receiver.poll_recv(context));
        let unfinished = unfinished
            .into_iter()
            .map(|(object, size)| UploadJob {
                object,
                size,
                unfinished: true,
                transfer: telemetry.begin(Operation::Upload),
            })
            .collect::<Vec<_>>();
        let worker =
            stream::select_with_strategy(accepted, stream::iter(unfinished), |(): &mut ()| {
                PollNext::Left
            })
            .for_each_concurrent(settings.concurrency.get(), move |job| {
                job.run(Arc::clone(&remote))
            });
        let queue = Self {
            sender,
            telemetry,
            enqueue_timeout: settings.enqueue_timeout,
        };
        (queue, tokio::spawn(worker))
    }

    pub(crate) async fn enqueue(&self, object: Reservation, size: u64) {
        let mut job = UploadJob {
            object,
            size,
            unfinished: false,
            transfer: self.telemetry.begin(Operation::Upload),
        };
        if let Ok(Ok(permit)) = time::timeout(self.enqueue_timeout, self.sender.reserve()).await {
            permit.send(job);
        } else {
            job.transfer.complete(Outcome::Rejected, 0);
            tracing::warn!(
                hash = %job.object.hash(),
                "upload queue saturated; artifact stays on disk until the next start"
            );
        }
    }
}
