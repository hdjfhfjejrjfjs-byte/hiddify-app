//! Thread-safe task cancellation and streaming progress registry for asynchronous
//! Rust downloads and network operations (`fetch_url`, `update_download`, `pipeline`).

use std::collections::{HashMap, VecDeque};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex, OnceLock};
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};

const PRE_CANCELLED_CAPACITY: usize = 256;
const REMOVED_RECENT_CAPACITY: usize = 512;
const ACTIVE_TASK_EVICT_THRESHOLD: usize = 4096;

#[derive(Debug)]
struct TaskEntry {
    cancelled: AtomicBool,
    received_bytes: AtomicU64,
    total_bytes: AtomicU64,
    finished: AtomicBool,
    wake_lock: Mutex<bool>,
    wake_cv: Condvar,
}

impl TaskEntry {
    fn new(cancelled: bool) -> Self {
        Self {
            cancelled: AtomicBool::new(cancelled),
            received_bytes: AtomicU64::new(0),
            total_bytes: AtomicU64::new(0),
            finished: AtomicBool::new(false),
            wake_lock: Mutex::new(false),
            wake_cv: Condvar::new(),
        }
    }
}

struct TaskRegistry {
    tasks: HashMap<u64, Arc<TaskEntry>>,
    pre_cancelled: VecDeque<u64>,
    removed: VecDeque<u64>,
}

impl TaskRegistry {
    fn new() -> Self {
        Self {
            tasks: HashMap::new(),
            pre_cancelled: VecDeque::with_capacity(PRE_CANCELLED_CAPACITY),
            removed: VecDeque::with_capacity(REMOVED_RECENT_CAPACITY),
        }
    }

    fn record_removed(&mut self, task_id: u64) {
        if !self.removed.contains(&task_id) {
            if self.removed.len() >= REMOVED_RECENT_CAPACITY {
                self.removed.pop_front();
            }
            self.removed.push_back(task_id);
        }
    }

    fn record_pre_cancelled(&mut self, task_id: u64) {
        if !self.pre_cancelled.contains(&task_id) {
            if self.pre_cancelled.len() >= PRE_CANCELLED_CAPACITY {
                self.pre_cancelled.pop_front();
            }
            self.pre_cancelled.push_back(task_id);
        }
    }

    fn take_pre_cancelled(&mut self, task_id: u64) -> bool {
        if let Some(pos) = self.pre_cancelled.iter().position(|&id| id == task_id) {
            self.pre_cancelled.remove(pos);
            true
        } else {
            false
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TaskProgressSnapshot {
    pub task_id: u64,
    pub received_bytes: u64,
    pub total_bytes: u64,
    pub cancelled: bool,
    pub finished: bool,
}

fn registry() -> &'static Mutex<TaskRegistry> {
    static REGISTRY: OnceLock<Mutex<TaskRegistry>> = OnceLock::new();
    REGISTRY.get_or_init(|| Mutex::new(TaskRegistry::new()))
}

/// Allocates a fresh non-zero task ID and registers it in the task table.
pub fn create_task() -> u64 {
    static NEXT_ID: AtomicU64 = AtomicU64::new(1);
    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    ensure_task(id);
    id
}

/// Ensures `task_id` exists in the registry (no-op if `task_id == 0`).
pub fn ensure_task(task_id: u64) {
    if task_id == 0 {
        return;
    }
    if let Ok(mut reg) = registry().lock() {
        if reg.tasks.contains_key(&task_id) {
            return;
        }
        let was_pre_cancelled = reg.take_pre_cancelled(task_id);
        reg.tasks
            .insert(task_id, Arc::new(TaskEntry::new(was_pre_cancelled)));
    }
}

fn get_entry(task_id: u64) -> Option<Arc<TaskEntry>> {
    if task_id == 0 {
        return None;
    }
    registry()
        .lock()
        .ok()
        .and_then(|reg| reg.tasks.get(&task_id).cloned())
}

/// Marks `task_id` as cancelled and immediately wakes any thread sleeping on `wait_or_cancelled`.
///
/// Never re-inserts a `TaskEntry` into `tasks` if `task_id` was already removed (preventing
/// zombie entry leaks when late `CancelToken` callbacks fire after `remove_task`).
pub fn cancel_task(task_id: u64) -> bool {
    if task_id == 0 {
        return false;
    }
    let entry = {
        let Ok(mut reg) = registry().lock() else {
            return false;
        };
        if let Some(existing) = reg.tasks.get(&task_id).cloned() {
            existing
        } else if reg.removed.contains(&task_id) {
            return false;
        } else {
            reg.record_pre_cancelled(task_id);
            return true;
        }
    };
    entry.cancelled.store(true, Ordering::SeqCst);
    if let Ok(mut guard) = entry.wake_lock.lock() {
        *guard = true;
        entry.wake_cv.notify_all();
    }
    true
}

/// Reports whether `task_id` has been cancelled (`false` when `task_id == 0`).
pub fn is_cancelled(task_id: u64) -> bool {
    if task_id == 0 {
        return false;
    }
    let Ok(reg) = registry().lock() else {
        return false;
    };
    if let Some(entry) = reg.tasks.get(&task_id) {
        entry.cancelled.load(Ordering::SeqCst)
    } else {
        reg.pre_cancelled.contains(&task_id)
    }
}

#[doc(hidden)]
pub fn active_task_count() -> usize {
    registry().lock().map(|reg| reg.tasks.len()).unwrap_or(0)
}

/// Sleeps for `duration`, waking early and returning `true` if `task_id` is cancelled.
pub fn wait_or_cancelled(task_id: u64, duration: Duration) -> bool {
    if task_id == 0 {
        std::thread::sleep(duration);
        return false;
    }
    ensure_task(task_id);
    let Some(entry) = get_entry(task_id) else {
        std::thread::sleep(duration);
        return false;
    };
    if entry.cancelled.load(Ordering::SeqCst) {
        return true;
    }
    let deadline = Instant::now() + duration;
    let Ok(mut guard) = entry.wake_lock.lock() else {
        std::thread::sleep(duration);
        return entry.cancelled.load(Ordering::SeqCst);
    };
    while !*guard && !entry.cancelled.load(Ordering::SeqCst) {
        let now = Instant::now();
        if now >= deadline {
            break;
        }
        let Ok((next_guard, _)) = entry.wake_cv.wait_timeout(guard, deadline - now) else {
            break;
        };
        guard = next_guard;
    }
    entry.cancelled.load(Ordering::SeqCst)
}

/// Updates streaming byte counters for `task_id`.
pub fn update_progress(task_id: u64, received_bytes: u64, total_bytes: u64) {
    if let Some(entry) = get_entry(task_id) {
        entry.received_bytes.store(received_bytes, Ordering::Relaxed);
        entry.total_bytes.store(total_bytes, Ordering::Relaxed);
    }
}

/// Marks `task_id` as finished while retaining its final snapshot until `remove_task`.
pub fn finish_task(task_id: u64) {
    if let Some(entry) = get_entry(task_id) {
        entry.finished.store(true, Ordering::Release);
    }
}

/// Reads the current progress/cancellation snapshot of `task_id`.
pub fn task_progress(task_id: u64) -> Option<TaskProgressSnapshot> {
    let entry = get_entry(task_id)?;
    Some(TaskProgressSnapshot {
        task_id,
        received_bytes: entry.received_bytes.load(Ordering::Relaxed),
        total_bytes: entry.total_bytes.load(Ordering::Relaxed),
        cancelled: entry.cancelled.load(Ordering::SeqCst),
        finished: entry.finished.load(Ordering::Acquire),
    })
}

/// Removes `task_id` from the global registry once the caller no longer needs its state.
pub fn remove_task(task_id: u64) {
    if task_id == 0 {
        return;
    }
    if let Ok(mut reg) = registry().lock() {
        reg.tasks.remove(&task_id);
        reg.take_pre_cancelled(task_id);
        reg.record_removed(task_id);
        // Bound registry size defensively against leaked IDs (> 4096 finished entries)
        if reg.tasks.len() > ACTIVE_TASK_EVICT_THRESHOLD {
            reg.tasks.retain(|_, v| !v.finished.load(Ordering::Relaxed));
        }
    }
}
