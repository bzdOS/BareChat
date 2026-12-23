// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Regression test: logging out aborted the process (SIGABRT) inside
// barechat_destroy.
//
// `notification_settings` keeps a clone of the matrix-sdk Client. destroy took
// `bc.client` and dropped it inside the runtime, but that clone was then the
// LAST owner of the Client's sqlite pool and went down with the Box, outside
// the runtime. Dropping the pool there panics, and a panic during drop is a
// panic-in-cleanup, which aborts and which catch_unwind cannot catch.
//
// An abort kills the test process, so the scenario runs in a child process
// (this same test binary, re-entered with an env flag) and the parent
// asserts on the child's exit status.

use crate::{barechat_destroy, make_client, BareChatClient};

const CHILD_FLAG: &str = "BARECHAT_DESTROY_CLONE_DROP_CHILD";

fn run_destroy_with_client_clone_in_notification_settings() {
    let dir = std::env::temp_dir().join(format!("destroy_clone_drop_{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let rt = tokio::runtime::Runtime::new().expect("runtime");
    // No network: with a full homeserver URL the builder does not probe.
    let client = rt
        .block_on(make_client("http://127.0.0.1:1", dir.to_str(), None))
        .expect("offline client with sqlite store");
    // notification_settings() requires a logged-in client; restore a
    // synthetic session (no network involved).
    rt.block_on(client.restore_session(matrix_sdk::authentication::matrix::MatrixSession {
        meta: matrix_sdk::SessionMeta {
            user_id: matrix_sdk::ruma::user_id!("@u:localhost").to_owned(),
            device_id: "DEVICE".into(),
        },
        tokens: matrix_sdk::SessionTokens {
            access_token: "token".to_owned(),
            refresh_token: None,
        },
    }))
    .expect("restore synthetic session");
    let settings = rt.block_on(client.notification_settings());
    let mut bc = BareChatClient::for_tests(rt, Some(client));
    bc.notification_settings = std::sync::Mutex::new(Some(settings));
;
    // Marker: everything above (the setup) worked. A death AFTER this line is
    // destroy's; a death before it is the harness's own and proves nothing.
    println!("SETUP_OK");
    barechat_destroy(Box::into_raw(Box::new(bc)));
    // The client is closed on the teardown thread: an abort there must still
    // happen before this child reports success.
    crate::store::wait_teardown(None);
    println!("DESTROY_RETURNED");
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn destroy_survives_client_clone_held_by_notification_settings() {
    if std::env::var_os(CHILD_FLAG).is_some() {
        run_destroy_with_client_clone_in_notification_settings();
        return;
    }
    let out = std::process::Command::new(std::env::current_exe().unwrap())
        .args([
            "--exact",
            // libtest names are crate-relative: strip the crate name.
            concat!(module_path!(), "::destroy_survives_client_clone_held_by_notification_settings").trim_start_matches("barechat_core::"),
            "--nocapture",
            "--test-threads=1",
        ])
        .env(CHILD_FLAG, "1")
        .output()
        .expect("spawn child");
    let stdout = String::from_utf8_lossy(&out.stdout);
    assert!(
        stdout.contains("SETUP_OK"),
        "harness setup failed before destroy ran (proves nothing about destroy):\nstdout:\n{}\nstderr:\n{}",
        stdout,
        String::from_utf8_lossy(&out.stderr)
    );
    assert!(
        out.status.success() && stdout.contains("DESTROY_RETURNED"),
        "child died (status {:?}) — barechat_destroy aborted.\nstderr tail:\n{}",
        out.status,
        String::from_utf8_lossy(&out.stderr)
            .lines()
            .rev()
            .take(15)
            .collect::<Vec<_>>()
            .join("\n")
    );
    // The child must have actually run the scenario, not filtered it out.
    assert!(
        String::from_utf8_lossy(&out.stdout).contains("1 passed"),
        "child did not run the test:\n{}",
        String::from_utf8_lossy(&out.stdout)
    );
}
