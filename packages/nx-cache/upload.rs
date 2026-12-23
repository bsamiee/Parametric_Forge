use std::num::NonZero;
use std::sync::Arc;

use futures_util::stream::{self, StreamExt};
use tokio::sync::mpsc;
use tokio::task::JoinHandle;

use crate::disk::Reservation;
use crate::remote::RemoteStore;
use crate::telemetry::{Operation, Outcome, Telemetry, Transfer};

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug)]
struct UploadJob {
    object: Reservation,
    size: u64,
    transfer: Transfer,
}

impl UploadJob {
    #[tracing::instrument(skip_all, fields(hash = %self.object.hash()))]
    async fn run(mut self, remote: Arc<RemoteStore>) {
        let hash = self.object.hash();
        let persisted = async {
            let sent = if remote.holds(hash, self.size).await? {
                (Outcome::Present, 0)
            } else {
                remote.upload(hash, &self.object.path(), self.size).await?;
                (Outcome::Stored, self.size)
            };
            self.object.mark_persisted().await.map(|()| sent)
        }
        .await;
        match persisted {
            Ok((outcome, bytes)) => self.transfer.complete(outcome, bytes),
            Err(error) => self.transfer.fail(&error),
        }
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
        concurrency: NonZero<usize>,
        unfinished: Vec<(Reservation, u64)>,
    ) -> (Self, JoinHandle<()>) {
        let (jobs, mut accepted) = mpsc::unbounded_channel::<UploadJob>();
        let worker = stream::poll_fn(move |context| accepted.poll_recv(context))
            .for_each_concurrent(concurrency.get(), move |job| job.run(Arc::clone(&remote)));
        let queue = Self { jobs, telemetry };
        for (object, size) in unfinished {
            queue.enqueue(object, size);
        }
        (queue, tokio::spawn(worker))
    }

    pub(crate) fn enqueue(&self, object: Reservation, size: u64) {
        _ = self.jobs.send(UploadJob {
            object,
            size,
            transfer: self.telemetry.begin(Operation::Upload),
        });
    }
}
