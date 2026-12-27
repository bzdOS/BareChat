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
    use crate::media::{attachment_to_file, erase_media_urls, media_entry, store_decrypted_media, wipe_plain_dir, MediaDirs};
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
        // a copy 0.7.0 left under the address is what this sender encrypted: it is taken over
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

    fn sealed(url: &str, plain: &[u8]) -> serde_json::Value {
        let mut cursor = std::io::Cursor::new(plain.to_vec());
        let mut encryptor = matrix_sdk_crypto::AttachmentEncryptor::new(&mut cursor);
        std::io::Read::read_to_end(&mut encryptor, &mut Vec::new()).unwrap();
        let mut file = serde_json::to_value(encryptor.finish()).unwrap();
        file["url"] = url.into();
        file
    }

    // A copy is shown for the attachment it was made from and for no other of
    // the same address.
    #[tokio::test]
    async fn a_copy_belongs_to_one_attachment_not_to_its_address() {
        let addr = server().await;
        let client = make_client(&format!("http://{addr}"), None, None).await.expect("client");
        client.restore_session(matrix_sdk::authentication::matrix::MatrixSession {
            meta: matrix_sdk::SessionMeta { user_id: matrix_sdk::ruma::user_id!("@u:localhost").to_owned(), device_id: "PLAIN".into() },
            tokens: matrix_sdk::SessionTokens { access_token: "tok_plain".to_owned(), refresh_token: None },
        }).await.expect("restore");
        let base = std::env::temp_dir().join(format!("bc_media_entry_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        let dirs = MediaDirs { cache: base.join("media_cache"), archive: base.join("media_archive"), plain: base.join("media_plain") };
        let key = [3u8; 32];
        let url = "mxc://localhost/one";
        let open = serde_json::json!({ "url": url });
        let get = async |file: &serde_json::Value| {
            attachment_to_file(&client, &dirs, &key, &file.to_string(), None, None).await
                .map(|path| std::fs::read(path).unwrap())
        };

        // after the unencrypted one: the encrypted one is not served its copy,
        // and what the server has does not match the sender's checksum
        assert_eq!(get(&open).await.unwrap(), b"PLAIN-BYTES");
        let first = sealed(url, b"FIRST");
        assert!(get(&first).await.is_err(), "another attachment's copy was shown");

        // two encrypted ones of one address keep a copy each
        let second = sealed(url, b"SECOND");
        store_decrypted_media(&dirs, &key, &media_entry(url, &first), None, b"FIRST").unwrap();
        assert!(get(&second).await.is_err(), "another sender's copy was shown");
        store_decrypted_media(&dirs, &key, &media_entry(url, &second), None, b"SECOND").unwrap();
        assert_eq!(get(&first).await.unwrap(), b"FIRST");
        assert_eq!(get(&second).await.unwrap(), b"SECOND");
        assert_eq!(get(&open).await.unwrap(), b"PLAIN-BYTES");

        // the address erases them all, players' names too
        let mut played = first.clone();
        played["ext"] = "mp4".into();
        assert_eq!(get(&played).await.unwrap(), b"FIRST");
        assert_eq!(erase_media_urls(&dirs, &key, &[url.to_owned()]), 1);
        assert_eq!(std::fs::read_dir(&dirs.plain).unwrap().count(), 0, "a working copy outlived the erase");
        assert!(get(&first).await.is_err() && get(&second).await.is_err());

        // a copy 0.7.0 left under the address alone: only for whom it was sealed
        let old = "mxc://localhost/old";
        let theirs = sealed(old, b"OLD");
        store_decrypted_media(&dirs, &key, old, None, b"OLD").unwrap();
        assert!(get(&sealed(old, b"OTHER")).await.is_err(), "an unchecked old copy was shown");
        assert_eq!(get(&theirs).await.unwrap(), b"OLD");

        // addresses that differ in a sign keep copies apart
        let (dot, dash) = (serde_json::json!({"url": "mxc://a.b/x"}), serde_json::json!({"url": "mxc://a-b/x"}));
        let a = store_decrypted_media(&dirs, &key, &media_entry("mxc://a.b/x", &dot), None, b"DOT").unwrap();
        let b = store_decrypted_media(&dirs, &key, &media_entry("mxc://a-b/x", &dash), None, b"DASH").unwrap();
        assert_ne!(a, b);
        let _ = std::fs::remove_dir_all(base);
    }
}
// END_PLAIN_MEDIA_TESTS
