// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// START_PLAIN_MEDIA_TESTS
// purpose: an attachment sent without encryption becomes a file through the
//   core's request, against a server that answers 401 without the token.
#[cfg(test)]
mod plain_media_tests {
    use super::*;
    use crate::media::{attachment_to_file, erase_media_urls, store_decrypted_media, wipe_plain_dir, MediaDirs};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    async fn server() -> std::net::SocketAddr {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            loop {
                let Ok((mut sock, _)) = listener.accept().await else { return };
                tokio::spawn(async move {
                    let mut buf = vec![0u8; 8192];
                    let mut got = String::new();
                    while !got.contains("\r\n\r\n") {
                        match sock.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => got.push_str(&String::from_utf8_lossy(&buf[..n])),
                        }
                    }
                    let path = got.split_whitespace().nth(1).unwrap_or("/").to_string();
                    let authed = got.to_lowercase().contains("authorization: bearer tok_plain");
                    let (code, body) = if path.contains("/versions") {
                        (200, r#"{"versions":["v1.11"]}"#)
                    } else if path.starts_with("/_matrix/client/v1/media/download/") && authed {
                        (200, "PLAIN-BYTES")
                    } else {
                        (401, r#"{"errcode":"M_MISSING_TOKEN","error":"no"}"#)
                    };
                    let resp = format!(
                        "HTTP/1.1 {code} X\r\nContent-Type: application/octet-stream\r\nContent-Disposition: inline\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                        body.len()
                    );
                    let _ = sock.write_all(resp.as_bytes()).await;
                });
            }
        });
        addr
    }

    #[tokio::test]
    async fn an_unencrypted_attachment_is_fetched_with_the_token_and_cached() {
        let addr = server().await;
        let client = make_client(&format!("http://{addr}"), None, None).await.expect("client");
        client.restore_session(matrix_sdk::authentication::matrix::MatrixSession {
            meta: matrix_sdk::SessionMeta { user_id: matrix_sdk::ruma::user_id!("@u:localhost").to_owned(), device_id: "PLAIN".into() },
            tokens: matrix_sdk::SessionTokens { access_token: "tok_plain".to_owned(), refresh_token: None },
        }).await.expect("restore");
        let base = std::env::temp_dir().join(format!("bc_plain_media_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        let dirs = MediaDirs { cache: base.join("media_cache"), archive: base.join("media_archive"), plain: base.join("media_plain") };
        let key = [3u8; 32];
        let file = r#"{"url":"mxc://localhost/voice"}"#;

        let path = attachment_to_file(&client, &dirs, &key, file, Some("!r:localhost"), Some("$e"))
            .await.expect("downloaded with the token");
        assert_eq!(std::fs::read(&path).unwrap(), b"PLAIN-BYTES");
        assert_eq!(attachment_to_file(&client, &dirs, &key, file, None, None).await.unwrap(), path, "cache hit");
        // the same copy under a player's name: a second name, not a second download or file
        let named = attachment_to_file(&client, &dirs, &key, r#"{"url":"mxc://localhost/voice","ext":"m4a"}"#, None, None)
            .await.expect("named for a player");
        assert_eq!(named, path.with_extension("m4a"));
        assert_eq!(std::fs::read(&named).unwrap(), b"PLAIN-BYTES");
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            assert_eq!(std::fs::metadata(&named).unwrap().ino(), std::fs::metadata(&path).unwrap().ino());
        }
        for bad in ["M4A", "../x", "", "abcdefghij"] {
            let file = serde_json::json!({"url": "mxc://localhost/voice", "ext": bad}).to_string();
            assert_eq!(attachment_to_file(&client, &dirs, &key, &file, None, None).await.unwrap(), path, "{bad}");
        }

        // encrypted: the sender's keys, the same naming
        let mut cursor = std::io::Cursor::new(b"SECRET-BYTES".to_vec());
        let mut encryptor = matrix_sdk_crypto::AttachmentEncryptor::new(&mut cursor);
        let mut sealed = Vec::new();
        std::io::Read::read_to_end(&mut encryptor, &mut sealed).unwrap();
        let mut file = serde_json::to_value(encryptor.finish()).unwrap();
        file["url"] = "mxc://localhost/secret".into();
        file["ext"] = "webm".into();
        store_decrypted_media(&dirs, &key, "mxc://localhost/secret", None, b"SECRET-BYTES").unwrap();
        let secret = attachment_to_file(&client, &dirs, &key, &file.to_string(), None, None).await.expect("encrypted");
        assert!(secret.to_string_lossy().ends_with(".webm"), "{secret:?}");
        assert_eq!(std::fs::read(&secret).unwrap(), b"SECRET-BYTES");

        // erased with the attachment, and clearing counts the bytes once
        assert_eq!(erase_media_urls(&dirs, &key, &["mxc://localhost/voice".to_owned()]), 1);
        assert!(!named.exists() && !path.exists());
        assert_eq!(wipe_plain_dir(&dirs.plain), b"SECRET-BYTES".len() as u64);
        assert!(!secret.exists());

        for other in [r#"{"url":"http://localhost/x"}"#, r#"{}"#] {
            assert!(attachment_to_file(&client, &dirs, &key, other, None, None).await.is_err(), "{other}");
        }
        let _ = std::fs::remove_dir_all(base);
    }
}
// END_PLAIN_MEDIA_TESTS
