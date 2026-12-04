#![allow(unused_imports)]

use hiddify_standalone_tests::prelude::*;
use hiddify_net::cancel::*;

#[test]
fn cancel_wakes_waiter_immediately_and_tracks_progress() {
    let id = create_task();
    assert!(!is_cancelled(id));
    update_progress(id, 512, 2048);
    let snap = task_progress(id).expect("snapshot");
    assert_eq!(snap.received_bytes, 512);
    assert_eq!(snap.total_bytes, 2048);

    let waiter = std::thread::spawn(move || {
        let start = Instant::now();
        let cancelled = wait_or_cancelled(id, Duration::from_secs(5));
        (cancelled, start.elapsed())
    });
    std::thread::sleep(Duration::from_millis(30));
    assert!(cancel_task(id));
    let (cancelled, elapsed) = waiter.join().expect("join");
    assert!(cancelled);
    assert!(elapsed < Duration::from_secs(1), "elapsed={elapsed:?}");
    remove_task(id);

    // M1 regression: cancelling an already-removed task must NOT re-insert a zombie entry
    let baseline = active_task_count();
    assert!(!cancel_task(id));
    assert!(!is_cancelled(id));
    assert_eq!(active_task_count(), baseline);

    // Pre-cancelling an unseen custom task ID stays bounded without inserting into TASKS
    let pre_id = 9_999_991;
    assert!(cancel_task(pre_id));
    assert_eq!(active_task_count(), baseline);
    assert!(is_cancelled(pre_id));
    ensure_task(pre_id);
    assert!(is_cancelled(pre_id));
    remove_task(pre_id);
    assert_eq!(active_task_count(), baseline);
}
