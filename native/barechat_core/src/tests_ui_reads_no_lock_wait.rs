// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// START_UI_READS_NO_LOCK_WAIT_TESTS
// purpose: The three UI-isolate reads (barechat_sync_state, barechat_sync_poll,
//   barechat_startup_progress) never wait for a lock a sync-task worker holds
//   (a descheduled holder once made them take 350-950 ms). Each is called on a
//   real handle while another thread holds the real mutex for 2 s and must
//   answer within 100 ms: the last value it saw (sync_state, startup_progress)
//   or "{}" (sync_poll, whose payload survives for the next poll).
#[cfg(test)]
mod ui_reads_no_lock_wait_tests {
    use super::*;
    use std::time::{Duration, Instant};

    const BOUND: Duration = Duration::from_millis(100);

    fn call(f: extern "C" fn(*mut BareChatClient) -> *mut c_char, h: *mut BareChatClient) -> (String, Duration) {
        let t = Instant::now();
        let p = f(h);
        let took = t.elapsed();
        let s = unsafe { std::ffi::CStr::from_ptr(p) }.to_string_lossy().into_owned();
        barechat_free_string(p);
        (s, took)
    }

    /// Holds `lock` from another thread for 2 s; returns once it is held.
    fn hold<T: Send + 'static>(m: Arc<Mutex<T>>) -> std::thread::JoinHandle<()> {
        let (tx, rx) = std::sync::mpsc::channel();
        let j = std::thread::spawn(move || {
            let _g = m.lock().unwrap();
            tx.send(()).unwrap();
            std::thread::sleep(Duration::from_secs(2));
        });
        rx.recv().unwrap();
        j
    }

    #[test]
    fn sync_state_answers_last_value_while_lock_is_held() {
        let h = barechat_init(std::ptr::null(), std::ptr::null());
        let bc = unsafe { &*h };
        bc.sync.lock().unwrap().status.consecutive_failures = 7;
        let (free, _) = call(barechat_sync_state, h);
        assert!(free.contains("\"consecutive_failures\":7"), "{free}");
        let j = hold(bc.sync.clone());
        let (busy, took) = call(barechat_sync_state, h);
        assert!(took < BOUND, "sync_state waited {took:?}");
        assert_eq!(busy, free, "busy read gives the last value");
        j.join().unwrap();
        barechat_destroy(h);
    }

    #[test]
    fn sync_state_first_call_busy_gives_default() {
        let h = barechat_init(std::ptr::null(), std::ptr::null());
        let bc = unsafe { &*h };
        let j = hold(bc.sync.clone());
        let (busy, took) = call(barechat_sync_state, h);
        assert!(took < BOUND, "sync_state waited {took:?}");
        assert!(busy.contains("\"consecutive_failures\":0"), "{busy}");
        j.join().unwrap();
        barechat_destroy(h);
    }

    #[test]
    fn sync_poll_answers_empty_while_busy_then_payload_once() {
        let h = barechat_init(std::ptr::null(), std::ptr::null());
        let bc = unsafe { &*h };
        bc.sync.lock().unwrap().result = Some(r#"{"p":1}"#.to_string());
        let j = hold(bc.sync.clone());
        let (busy, took) = call(barechat_sync_poll, h);
        assert!(took < BOUND, "sync_poll waited {took:?}");
        assert_eq!(busy, "{}");
        j.join().unwrap();
        assert_eq!(call(barechat_sync_poll, h).0, r#"{"p":1}"#);
        assert_eq!(call(barechat_sync_poll, h).0, "{}", "payload delivered exactly once");
        barechat_destroy(h);
    }

    #[test]
    fn startup_progress_answers_last_value_while_lock_is_held() {
        let h = barechat_init(std::ptr::null(), std::ptr::null());
        let bc = unsafe { &*h };
        startup_progress_update(&bc.account, |p| p.begin_login());
        let (free, _) = call(barechat_startup_progress, h);
        assert!(free.contains("first_sync"), "{free}");
        let acc = bc.account.clone();
        let (tx, rx) = std::sync::mpsc::channel();
        let j = std::thread::spawn(move || {
            let _g = acc.startup_progress.lock().unwrap();
            tx.send(()).unwrap();
            std::thread::sleep(Duration::from_secs(2));
        });
        rx.recv().unwrap();
        let (busy, took) = call(barechat_startup_progress, h);
        assert!(took < BOUND, "startup_progress waited {took:?}");
        assert_eq!(busy, free);
        j.join().unwrap();
        barechat_destroy(h);
    }

    #[test]
    fn chat_list_state_answers_last_value_while_model_is_locked() {
        let h = barechat_init(std::ptr::null(), std::ptr::null());
        let bc = unsafe { &*h };
        let cfg = std::ffi::CString::new("{}").unwrap();
        let read = || {
            let t = Instant::now();
            let p = crate::room_list::barechat_chat_list_state(h, cfg.as_ptr());
            let took = t.elapsed();
            let s = unsafe { std::ffi::CStr::from_ptr(p) }.to_string_lossy().into_owned();
            barechat_free_string(p);
            (s, took)
        };
        let account = bc.account.clone();
        let (tx, rx) = std::sync::mpsc::channel();
        let (free, _) = read();
        let j = std::thread::spawn(move || {
            let _g = account.chat_list.lock().unwrap();
            tx.send(()).unwrap();
            std::thread::sleep(Duration::from_secs(2));
        });
        rx.recv().unwrap();
        let (busy, took) = read();
        assert!(took < BOUND, "chat_list_state waited {took:?} for the model lock");
        assert_eq!(busy, free);
        j.join().unwrap();
        barechat_destroy(h);
    }

    #[test]
    fn chat_list_state_is_built_again_only_when_rev_or_config_changed() {
        let h = barechat_init(std::ptr::null(), std::ptr::null());
        let bc = unsafe { &*h };
        let read = |cfg: &str| {
            let cfg = std::ffi::CString::new(cfg).unwrap();
            let p = crate::room_list::barechat_chat_list_state(h, cfg.as_ptr());
            let s = unsafe { std::ffi::CStr::from_ptr(p) }.to_string_lossy().into_owned();
            barechat_free_string(p);
            s
        };
        read("{}");
        // Mark the kept answer: seeing the mark means nothing was built.
        bc.account.chat_list_last.lock().unwrap().as_mut().unwrap().json = "kept".into();
        assert_eq!(read("{}"), "kept");
        bc.account.chat_list.lock().unwrap().rev += 1;
        assert!(read("{}").contains("\"ok\":true"));
        bc.account.chat_list_last.lock().unwrap().as_mut().unwrap().json = "kept".into();
        assert!(read(r#"{"inactive_days":7}"#).contains("\"ok\":true"));
        barechat_destroy(h);
    }

}
// END_UI_READS_NO_LOCK_WAIT_TESTS
