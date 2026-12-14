use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

use serde::Serialize;

use crate::disk::DiskStats;

// --- [CONSTANTS] -----------------------------------------------------------------------

const HISTOGRAM_BUCKETS: usize = 24;
const BASE_BUCKET_US: u64 = 100;

// --- [TYPES] ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum LatencyTier {
    DiskHit,
    R2Hit,
    Put,
}

// --- [MODELS] --------------------------------------------------------------------------

#[derive(Debug, Serialize)]
pub(crate) struct TierLatency {
    pub(crate) p50_ms: f64,
    pub(crate) p95_ms: f64,
}

#[derive(Debug, Serialize)]
pub(crate) struct StatsSnapshot {
    pub(crate) nvme_hits: u64,
    pub(crate) r2_hits: u64,
    pub(crate) misses: u64,
    pub(crate) hit_rate: f64,
    pub(crate) bytes_served: u64,
    pub(crate) bytes_stored: u64,
    pub(crate) disk_hit_latency: TierLatency,
    pub(crate) r2_hit_latency: TierLatency,
    pub(crate) put_latency: TierLatency,
    pub(crate) nvme_bytes: u64,
    pub(crate) max_disk_bytes: u64,
    pub(crate) entries: usize,
    pub(crate) upload_queue_depth: usize,
    pub(crate) upload_failures: u64,
    pub(crate) corrupt_evictions: u64,
}

#[derive(Debug)]
struct Histogram {
    buckets: [AtomicU64; HISTOGRAM_BUCKETS],
}

impl Histogram {
    fn new() -> Self {
        Self {
            buckets: std::array::from_fn(|_| AtomicU64::new(0)),
        }
    }

    fn record(&self, elapsed: Duration) {
        let micros = u64::try_from(elapsed.as_micros()).unwrap_or(u64::MAX);
        if let Some(bucket) = self.buckets.get(bucket_index(micros)) {
            bucket.fetch_add(1, Ordering::Relaxed);
        }
    }

    fn snapshot(&self) -> TierLatency {
        let counts = std::array::from_fn(|idx| {
            self.buckets
                .get(idx)
                .map_or(0, |slot| slot.load(Ordering::Relaxed))
        });
        TierLatency {
            p50_ms: quantile_ms(&counts, 50, 100),
            p95_ms: quantile_ms(&counts, 95, 100),
        }
    }
}

// --- [SERVICES] ------------------------------------------------------------------------

#[derive(Debug)]
pub(crate) struct Metrics {
    nvme_hits: AtomicU64,
    r2_hits: AtomicU64,
    misses: AtomicU64,
    bytes_served: AtomicU64,
    bytes_stored: AtomicU64,
    upload_failures: AtomicU64,
    corrupt_evictions: AtomicU64,
    disk_hit_latency: Histogram,
    r2_hit_latency: Histogram,
    put_latency: Histogram,
}

impl Metrics {
    pub(crate) fn new() -> Self {
        Self {
            nvme_hits: AtomicU64::new(0),
            r2_hits: AtomicU64::new(0),
            misses: AtomicU64::new(0),
            bytes_served: AtomicU64::new(0),
            bytes_stored: AtomicU64::new(0),
            upload_failures: AtomicU64::new(0),
            corrupt_evictions: AtomicU64::new(0),
            disk_hit_latency: Histogram::new(),
            r2_hit_latency: Histogram::new(),
            put_latency: Histogram::new(),
        }
    }

    pub(crate) fn record_nvme_hit(&self) {
        self.nvme_hits.fetch_add(1, Ordering::Relaxed);
    }

    pub(crate) fn record_r2_hit(&self) {
        self.r2_hits.fetch_add(1, Ordering::Relaxed);
    }

    pub(crate) fn record_miss(&self) {
        self.misses.fetch_add(1, Ordering::Relaxed);
    }

    pub(crate) fn add_bytes_served(&self, bytes: u64) {
        self.bytes_served.fetch_add(bytes, Ordering::Relaxed);
    }

    pub(crate) fn add_bytes_stored(&self, bytes: u64) {
        self.bytes_stored.fetch_add(bytes, Ordering::Relaxed);
    }

    pub(crate) fn record_upload_failure(&self) {
        self.upload_failures.fetch_add(1, Ordering::Relaxed);
    }

    pub(crate) fn record_corrupt_eviction(&self) {
        self.corrupt_evictions.fetch_add(1, Ordering::Relaxed);
    }

    pub(crate) fn record_latency(&self, tier: LatencyTier, elapsed: Duration) {
        match tier {
            LatencyTier::DiskHit => self.disk_hit_latency.record(elapsed),
            LatencyTier::R2Hit => self.r2_hit_latency.record(elapsed),
            LatencyTier::Put => self.put_latency.record(elapsed),
        }
    }

    pub(crate) fn snapshot(
        &self,
        disk: DiskStats,
        max_disk_bytes: u64,
        upload_queue_depth: usize,
    ) -> StatsSnapshot {
        let nvme_hits = self.nvme_hits.load(Ordering::Relaxed);
        let r2_hits = self.r2_hits.load(Ordering::Relaxed);
        let misses = self.misses.load(Ordering::Relaxed);
        let total_hits = nvme_hits.saturating_add(r2_hits);
        let total_reads = total_hits.saturating_add(misses);

        StatsSnapshot {
            nvme_hits,
            r2_hits,
            misses,
            hit_rate: ratio(total_hits, total_reads),
            bytes_served: self.bytes_served.load(Ordering::Relaxed),
            bytes_stored: self.bytes_stored.load(Ordering::Relaxed),
            disk_hit_latency: self.disk_hit_latency.snapshot(),
            r2_hit_latency: self.r2_hit_latency.snapshot(),
            put_latency: self.put_latency.snapshot(),
            nvme_bytes: disk.total_bytes,
            max_disk_bytes,
            entries: disk.entries,
            upload_queue_depth,
            upload_failures: self.upload_failures.load(Ordering::Relaxed),
            corrupt_evictions: self.corrupt_evictions.load(Ordering::Relaxed),
        }
    }
}

// --- [OPERATIONS] ----------------------------------------------------------------------

const fn bucket_index(micros: u64) -> usize {
    if micros <= BASE_BUCKET_US {
        return 0;
    }
    let scaled = micros / BASE_BUCKET_US;
    let bit = 63_u32.saturating_sub(scaled.leading_zeros());
    let index = (bit as usize).saturating_add(1);
    if index >= HISTOGRAM_BUCKETS {
        HISTOGRAM_BUCKETS - 1
    } else {
        index
    }
}

fn bucket_bounds_us(index: usize) -> (u32, u32) {
    let shift = u32::try_from(index).unwrap_or(0);
    let upper =
        u32::try_from(BASE_BUCKET_US.checked_shl(shift).unwrap_or(u64::MAX)).unwrap_or(u32::MAX);
    let lower = if index == 0 { 0 } else { upper / 2 };
    (lower, upper)
}

fn ratio(numerator: u64, denominator: u64) -> f64 {
    if denominator == 0 {
        return 0.0;
    }
    let shift = 64_u32
        .saturating_sub(denominator.leading_zeros())
        .saturating_sub(32);
    let num = u32::try_from(numerator >> shift).unwrap_or(u32::MAX);
    let den = u32::try_from(denominator >> shift)
        .unwrap_or(u32::MAX)
        .max(1);
    f64::from(num) / f64::from(den)
}

fn quantile_ms(buckets: &[u64; HISTOGRAM_BUCKETS], pct_num: u64, pct_den: u64) -> f64 {
    let total: u64 = buckets.iter().copied().sum();
    if total == 0 {
        return 0.0;
    }
    let target = total.saturating_mul(pct_num).div_ceil(pct_den).max(1);
    buckets
        .iter()
        .copied()
        .enumerate()
        .scan(0_u64, |cumulative, (index, count)| {
            let prev = *cumulative;
            *cumulative = prev.saturating_add(count);
            Some((index, prev, count, *cumulative))
        })
        .find(|(_, _, _, cumulative)| *cumulative >= target)
        .map_or(0.0, |(index, prev, count, _)| {
            let (lower_us, upper_us) = bucket_bounds_us(index);
            let within = ratio(target.saturating_sub(prev), count);
            let span_us = f64::from(upper_us.saturating_sub(lower_us));
            span_us.mul_add(within, f64::from(lower_us)) / 1000.0
        })
}
