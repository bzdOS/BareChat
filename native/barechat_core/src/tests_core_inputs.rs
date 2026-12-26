// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//! What the core is handed from outside: a login answer, an exported file, a
//! store key, a buffer.
use std::ffi::{CStr, CString};

use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;

use super::*;
use crate::client_build::{make_client, passed_store_key};

/// A homeserver of this machine whose login answer names `moved` as the address
/// to use from then on.
async fn homeserver_naming(moved: &'static str) -> String {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}/", listener.local_addr().unwrap());
    tokio::spawn(async move {
        loop {
            let Ok((mut sock, _)) = listener.accept().await else { return };
            tokio::spawn(async move {
                let mut buf = vec![0u8; 16384];
                let n = match sock.read(&mut buf).await { Ok(n) if n > 0 => n, _ => return };
                let head = String::from_utf8_lossy(&buf[..n]).to_string();
                let path = head.split_whitespace().nth(1).unwrap_or("/").to_string();
                let (code, body) = if path.contains("/versions") {
                    (200, r#"{"versions":["v1.1"]}"#.to_string())
                } else if path.contains("/login") {
                    (200, format!(
                        r#"{{"user_id":"@u:localhost","access_token":"t","device_id":"D","well_known":{{"m.homeserver":{{"base_url":"{moved}"}}}}}}"#
                    ))
                } else {
                    (404, "{}".to_string())
                };
                let resp = format!(
                    "HTTP/1.1 {code} X\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len());
                let _ = sock.write_all(resp.as_bytes()).await;
            });
        }
    });
    url
}

#[tokio::test(flavor = "multi_thread")]
async fn a_login_answer_does_not_move_the_client() {
    for by_token in [false, true] {
        let url = homeserver_naming("http://elsewhere.invalid/").await;
        let client = make_client(&url, None, None).await.unwrap();
        if by_token {
            client.matrix_auth().login_token("t").send().await.unwrap();
        } else {
            client.matrix_auth().login_username("u", "p").send().await.unwrap();
        }
        assert_eq!(client.homeserver().as_str(), url, "by_token={by_token}");
    }
}

#[test]
fn an_export_file_cannot_choose_its_rounds() {
    let real = r#"{"format":"barechat-session-export-v1","kdf":"pbkdf2-hmac-sha256","kdf_iterations":N,"salt":"AAAAAAAAAAAAAAAAAAAAAA==","nonce":"AAAAAAAAAAAAAAAA","ciphertext":"AAAA"}"#;
    for rounds in ["1", "599999", "10000001"] {
        let got = crate::session_export::decrypt_session_export(&real.replace('N', rounds), "p").err();
        assert_eq!(got.as_deref(), Some("Corrupt export file"), "rounds={rounds}");
    }
}

fn c(text: &str) -> CString {
    CString::new(text).unwrap()
}

#[test]
fn a_key_that_is_passed_but_broken_is_an_error() {
    assert_eq!(passed_store_key(""), Ok(None));
    assert!(passed_store_key("not a key").is_err());

    let dir = std::env::temp_dir().join(format!("bc-core-inputs-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    let path = c(dir.to_str().unwrap());
    let handle = barechat_init(path.as_ptr(), c("not a key").as_ptr());
    assert!(handle.is_null(), "a broken key must not open a store in the open");
    assert!(!dir.exists(), "nothing is made under a broken key");

    let saved = crate::client_build::SavedSession {
        homeserver: "http://127.0.0.1:1/".to_owned(),
        session: matrix_sdk::authentication::matrix::MatrixSession {
            meta: matrix_sdk::SessionMeta {
                user_id: ruma::UserId::parse("@u:localhost").unwrap(),
                device_id: "D".into(),
            },
            tokens: matrix_sdk::SessionTokens { access_token: "t".to_owned(), refresh_token: None },
        },
    };
    let file = crate::session_export::encrypt_saved_session(&saved, "p").unwrap();
    let answer = barechat_import_session(path.as_ptr(), c(&file).as_ptr(), c("p").as_ptr(), c("not a key").as_ptr());
    let answer = unsafe { CStr::from_ptr(answer) }.to_string_lossy().into_owned();
    assert!(answer.contains("error"), "got: {answer}");
    assert!(!crate::client_build::session_file(dir.to_str().unwrap()).exists());
}

#[test]
fn a_buffer_is_checked_before_it_is_read() {
    let byte = [7u8];
    unsafe {
        assert_eq!(ffi_bytes(byte.as_ptr(), 1), Some(&byte[..]));
        assert_eq!(ffi_bytes(std::ptr::null(), 0), Some(&[][..]));
        assert_eq!(ffi_bytes(std::ptr::null(), 5), None);
        assert_eq!(ffi_bytes(byte.as_ptr(), -1), None);
    }
    let handle = barechat_init(std::ptr::null(), std::ptr::null());
    assert_eq!(barechat_archive_sent_media(handle, std::ptr::null(), 5), -1);
    let (mime, op) = (c("a/b"), c("upload"));
    assert_eq!(barechat_upload_media(handle, std::ptr::null(), 5, mime.as_ptr(), std::ptr::null(), op.as_ptr()), -1);
    assert_eq!(barechat_upload_media(handle, byte.as_ptr(), -1, mime.as_ptr(), std::ptr::null(), op.as_ptr()), -1);
    barechat_destroy(handle);
}
