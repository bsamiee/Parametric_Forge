use std::iter;
use std::time::Duration;

use tokio::time;
use tokio_util::sync::CancellationToken;

use crate::disk::{Reservation, digest};
use crate::error::CacheError;
use crate::remote::RemoteStore;
use crate::telemetry::{Outcome, Transfer};

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug)]
pub(crate) struct Upload {
    pub(crate) object: Reservation,
    pub(crate) size: u64,
    pub(crate) digest: Option<String>,
    pub(crate) transfer: Transfer,
}

impl Upload {
    #[tracing::instrument(skip_all, fields(hash = %self.object.hash()))]
    pub(crate) async fn run(mut self, remote: &RemoteStore, closing: &CancellationToken) {
        let mut delays =
            iter::successors(Some(Duration::from_secs(1)), |delay| Some(*delay * 2)).take(5);
        let outcome = loop {
            match self.persist(remote).await {
                Err(error)
                    if !self.object.is_damaged(self.size).await
                        && let Some(delay) = delays.next() =>
                {
                    tracing::warn!(%error, "retrying remote upload");
                    self.transfer.retry();
                    let waited = closing.run_until_cancelled(time::sleep(delay)).await;
                    if waited.is_none() {
                        break Err(CacheError::Closing);
                    }
                }
                outcome => break outcome,
            }
        };
        self.transfer.settle(outcome.as_ref().copied());
        if outcome.is_err() && self.object.is_damaged(self.size).await {
            self.object.discard().await;
        }
    }

    async fn persist(&mut self, remote: &RemoteStore) -> Result<(Outcome, u64), CacheError> {
        let hash = self.object.hash();
        let path = self.object.path();
        let digest = match &self.digest {
            Some(digest) => digest,
            None => self.digest.insert(digest(path.clone(), self.size).await?),
        };
        let sent = if remote.holds(hash, digest).await? {
            (Outcome::Present, 0)
        } else {
            remote.upload(hash, path, self.size, digest).await?;
            (Outcome::Stored, self.size)
        };
        self.object.mark_persisted().await.map(|()| sent)
    }
}
