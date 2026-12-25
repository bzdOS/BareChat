// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! A system without root certificates (a bare Debian or Ubuntu install). The
//! roots are read from the environment's SSL_CERT_FILE/SSL_CERT_DIR, which are
//! process-wide, so the checks run in a child copy of this test binary.
#![cfg(target_os = "linux")]

use std::ffi::{CStr, CString};

use matrix_sdk::{SessionMeta, SessionTokens, authentication::matrix::MatrixSession};
use tokio::io::{AsyncReadExt, AsyncWriteExt};

use crate::client_build::{NO_ROOT_CERTIFICATES, make_client};
use crate::error_kinds::{auth_error_kind, errcode_kind};

/// A plain http server answering every request with `{"versions":["v1.11"]}`.
async fn local_server() -> String {
    let l = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}", l.local_addr().unwrap());
    tokio::spawn(async move {
        while let Ok((mut s, _)) = l.accept().await {
            tokio::spawn(async move {
                let mut buf = [0u8; 4096];
                let _ = s.read(&mut buf).await;
                let body = r#"{"versions":["v1.11"]}"#;
                let head = "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\nconnection: close";
                let answer = format!("{head}\r\ncontent-length: {}\r\n\r\n{body}", body.len());
                let _ = s.write_all(answer.as_bytes()).await;
            });
        }
    });
    url
}

fn refused<T>(what: &str, result: Result<T, String>) {
    let why = result.err().unwrap_or_else(|| panic!("{what}: no error without root certificates"));
    assert!(why.contains(NO_ROOT_CERTIFICATES), "{what}: {why}");
    assert_eq!(errcode_kind(&why), Some("no_root_certificates"), "{what}");
    assert_eq!(auth_error_kind(&why), Some("no_root_certificates"), "{what}");
}

#[test]
fn a_system_without_root_certificates_gets_an_error_and_keeps_working_locally() {
    let empty = std::env::temp_dir().join(format!("bc_no_ca_{}", std::process::id()));
    std::fs::create_dir_all(empty.join("certs")).unwrap();
    std::fs::write(empty.join("certs.pem"), "").unwrap();
    let out = std::process::Command::new(std::env::current_exe().unwrap())
        .args(["--ignored", "--exact", "tests_no_ca_certs::in_a_system_without_root_certificates", "--nocapture"])
        .env("SSL_CERT_FILE", empty.join("certs.pem"))
        .env("SSL_CERT_DIR", empty.join("certs"))
        .env("BC_NO_CA_DIR", &empty)
        .output()
        .unwrap();
    let _ = std::fs::remove_dir_all(&empty);
    let said = String::from_utf8_lossy(&out.stdout);
    assert!(
        out.status.success() && said.contains("1 passed"),
        "{said}\n{}",
        String::from_utf8_lossy(&out.stderr)
    );
}

#[test]
#[ignore = "run by the test above, in an environment without root certificates"]
fn in_a_system_without_root_certificates() {
    let Ok(dir) = std::env::var("BC_NO_CA_DIR") else { return };
    let rt = tokio::runtime::Builder::new_multi_thread().enable_all().build().unwrap();
    let local = rt.block_on(async {
        // Anything that would check an HTTPS server says why it cannot.
        refused("login by address", make_client("https://127.0.0.1:1", None, None).await);
        refused("login by server name", make_client("example.org", None, None).await);
        refused("server probe", crate::account_flows::resolve_homeserver("https://127.0.0.1:1").await);
        refused("versions probe", crate::account_flows::probe_versions("https://127.0.0.1:1").await);
        refused(
            "account recovery",
            crate::account_flows::submit_verification_token("https://127.0.0.1:1/t", "s", "c", "t").await,
        );

        // Plain http needs no certificates: the local server and agent work.
        let local = local_server().await;
        make_client(&local, None, None).await.expect("client for a local http server");
        crate::account_flows::probe_versions(&local).await.expect("probe of a local http server");
        let request = serde_json::json!({
            "method": "GET", "url": local, "headers_timeout_ms": 5000, "idle_timeout_ms": 5000,
        });
        let answer = crate::agent_http::run_agent_http(request.to_string()).await;
        assert!(answer.contains(r#""ok":true"#), "local agent: {answer}");
        local
    });

    // The program opens with a saved session of either kind.
    for (name, server, restored) in [("https", "https://127.0.0.1:1", false), ("http", local.as_str(), true)] {
        let path = format!("{dir}/{name}");
        std::fs::create_dir_all(&path).unwrap();
        let session = MatrixSession {
            meta: SessionMeta {
                user_id: matrix_sdk::ruma::UserId::parse("@u:localhost").unwrap(),
                device_id: "D".into(),
            },
            tokens: SessionTokens { access_token: "t".to_owned(), refresh_token: None },
        };
        crate::client_build::save_session(&path, server, &session, None);
        let db = CString::new(path.clone()).unwrap();
        let handle = crate::barechat_init(db.as_ptr(), std::ptr::null());
        assert!(!handle.is_null(), "{name}: the program does not open");
        assert_eq!(unsafe { &*handle }.client.is_some(), restored, "{name}: restored client");
        // A session that could not be restored stays on disk.
        assert!(crate::client_build::session_file(&path).exists(), "{name}: saved session kept");
        if !restored {
            let hs = CString::new("https://127.0.0.1:1").unwrap();
            let user = CString::new("u").unwrap();
            let password = CString::new("p").unwrap();
            crate::barechat_login(handle, hs.as_ptr(), user.as_ptr(), password.as_ptr());
            let said = (0..600).find_map(|_| {
                std::thread::sleep(std::time::Duration::from_millis(50));
                let p = crate::barechat_auth_poll(handle);
                (!p.is_null())
                    .then(|| unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned())
                    .filter(|s| s.contains("error"))
            });
            let said = said.expect("the login never answered");
            assert!(said.contains("no_root_certificates"), "login screen is told: {said}");
        }
        crate::barechat_destroy(handle);
    }
}
