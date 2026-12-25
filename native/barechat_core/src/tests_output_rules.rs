// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Rules for what the core writes and where it connects: valid JSON errors,
// owner-only files, plain http only on this machine unless typed.

use crate::client_build::{is_remote_plain_http, make_private_dir, write_file_replacing};

#[test]
fn an_error_with_quotes_is_still_one_json_string() {
    let msg = "no \"such\" room\\\n{x}";
    let ptr = ffi_core::err_json(msg);
    // SAFETY: a C string the core just allocated.
    let text = unsafe { std::ffi::CString::from_raw(ptr) }.into_string().unwrap();
    let v: serde_json::Value = serde_json::from_str(&text).expect(&text);
    assert_eq!(v["error"], msg);
}

#[test]
fn plain_http_is_local_only() {
    let remote = |u: &str| is_remote_plain_http(&reqwest::Url::parse(u).unwrap());
    for u in ["http://localhost:8008", "http://127.0.0.1", "http://[::1]:8008", "https://example.org"] {
        assert!(!remote(u), "{u}");
    }
    for u in ["http://example.org", "http://192.0.2.1", "http://localhost.example.org"] {
        assert!(remote(u), "{u}");
    }
}

#[cfg(unix)]
#[test]
fn files_and_the_store_directory_are_owner_only() {
    use std::os::unix::fs::PermissionsExt;
    let dir = std::env::temp_dir().join(format!("bc_owner_only_{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let mode = |p: &std::path::Path| std::fs::metadata(p).unwrap().permissions().mode() & 0o777;
    let file = dir.join("session.json");
    // A leftover temp file of an earlier write, open to all.
    std::fs::write(dir.join("session.json.tmp"), "old").unwrap();
    std::fs::set_permissions(dir.join("session.json.tmp"), std::fs::Permissions::from_mode(0o644)).unwrap();
    write_file_replacing(&file, b"x").unwrap();
    assert_eq!(mode(&file), 0o600);
    make_private_dir(dir.to_str().unwrap());
    assert_eq!(mode(&dir), 0o700);
    let _ = std::fs::remove_dir_all(&dir);
}
