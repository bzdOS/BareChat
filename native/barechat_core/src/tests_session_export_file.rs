// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! The exported session file: what passphrase it takes, who may read it, and
//! that files made with any passphrase still import.

use super::*;
use matrix_sdk::{SessionMeta, SessionTokens};

fn saved() -> SavedSession {
    SavedSession {
        homeserver: "http://127.0.0.1:1/".to_owned(),
        session: MatrixSession {
            meta: SessionMeta {
                user_id: UserId::parse("@alice:example.org").unwrap(),
                device_id: "DEVICE1".into(),
            },
            tokens: SessionTokens { access_token: "tok_export".to_owned(), refresh_token: None },
        },
    }
}

fn fresh(tag: &str) -> String {
    let dir = std::env::temp_dir().join(format!("bc_export_file_{tag}_{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    dir.to_str().unwrap().to_owned()
}

fn c(text: &str) -> CString {
    CString::new(text).unwrap()
}

fn taken(ptr: *mut c_char) -> serde_json::Value {
    let text = unsafe { std::ffi::CStr::from_ptr(ptr) }.to_str().unwrap().to_owned();
    unsafe { drop(CString::from_raw(ptr)) };
    serde_json::from_str(&text).unwrap()
}

fn import(dir: &str, export: &str, passphrase: &str) -> serde_json::Value {
    taken(barechat_import_session(c(dir).as_ptr(), c(export).as_ptr(), c(passphrase).as_ptr(), std::ptr::null()))
}

#[test]
fn export_refuses_a_weak_passphrase_and_writes_a_private_file() {
    let dir = fresh("export");
    let session = saved();
    save_session(&dir, &session.homeserver, &session.session, None);
    let handle = barechat_init(c(&dir).as_ptr(), c("").as_ptr());
    assert!(!handle.is_null());
    let file = format!("{dir}/out.bcsession");

    for weak in ["", "a", "elevenchars", "aaaaaaaaaaaaaaaa", "abababababababab", "493817265098"] {
        let answer = taken(barechat_export_session(handle, c(weak).as_ptr(), c(&file).as_ptr()));
        assert_eq!(answer["kind"], "weak_passphrase", "{weak:?}: {answer}");
        assert!(!Path::new(&file).exists(), "{weak:?} left a file");
    }

    let strong = "seven green lamps";
    let answer = taken(barechat_export_session(handle, c(strong).as_ptr(), c(&file).as_ptr()));
    assert_eq!(answer["ok"], true, "{answer}");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(std::fs::metadata(&file).unwrap().permissions().mode() & 0o777, 0o600);
    }
    let text = std::fs::read_to_string(&file).unwrap();
    assert!(!text.contains("tok_export"));
    let other = fresh("export_back");
    assert_eq!(import(&other, &text, strong)["user_id"], "@alice:example.org");

    // an existing file is never written over
    let again = taken(barechat_export_session(handle, c(strong).as_ptr(), c(&file).as_ptr()));
    assert!(again["error"].is_string(), "{again}");
    assert_eq!(std::fs::read_to_string(&file).unwrap(), text);

    barechat_destroy(handle);
    crate::store::wait_teardown(Some(&dir));
    let _ = std::fs::remove_dir_all(&dir);
    let _ = std::fs::remove_dir_all(&other);
}

#[test]
fn a_file_made_with_a_short_passphrase_still_imports() {
    let dir = fresh("old_file");
    let export = encrypt_saved_session(&saved(), "pw").unwrap();
    assert_eq!(import(&dir, &export, "pw")["user_id"], "@alice:example.org");
    let _ = std::fs::remove_dir_all(&dir);
}
