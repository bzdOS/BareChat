// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// START_CONSOLE_MEDIA_TESTS
// purpose: bc-console `send-file` / `fetch-media` / media fields of `view`:
//   pure unit tests plus a hand-rolled mock homeserver that records what the
//   real core code puts on the wire (upload body, sent event content).
#[cfg(test)]
mod console_media_tests {
    use super::*;
    use crate::console_media::*;
    use matrix_sdk::{SessionMeta, SessionTokens};
    use serde_json::{json, Value};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    const ROOM: &str = "!plainroom:localhost";
    const CYR: &str = "отчёт 2026.pdf";

    // ---------- pure ----------

    #[test]
    fn kind_from_extension_table() {
        let cases = [
            ("a.jpg", ConsoleMediaKind::Image), ("A.JPEG", ConsoleMediaKind::Image), ("x.png", ConsoleMediaKind::Image),
            ("v.mp4", ConsoleMediaKind::Video), ("v.MOV", ConsoleMediaKind::Video), ("v.webm", ConsoleMediaKind::Video),
            ("s.ogg", ConsoleMediaKind::Audio), ("s.mp3", ConsoleMediaKind::Audio), ("s.m4a", ConsoleMediaKind::Audio),
            ("a.zip", ConsoleMediaKind::File), ("отчёт 2026.pdf", ConsoleMediaKind::File),
            ("noext", ConsoleMediaKind::File), (".jpg", ConsoleMediaKind::File),
        ];
        for (name, want) in cases { assert_eq!(kind_from_name(name), want, "{name}"); }
        assert_eq!(mime_from_name("a.zip"), "application/zip");
        assert_eq!(mime_from_name("n.ogg"), "audio/ogg");
        assert_eq!(mime_from_name("x.JPG"), "image/jpeg");
        assert_eq!(ConsoleMediaKind::parse("video-note"), Some(ConsoleMediaKind::VideoNote));
        assert_eq!(ConsoleMediaKind::parse("sticker").map(|k| k.as_str()), Some("sticker"));
        assert_eq!(ConsoleMediaKind::parse("bogus"), None);
    }

    #[test]
    fn sha256_is_of_the_plaintext_bytes() {
        assert_eq!(sha256_hex(b"abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
        let line = send_result_json(ConsoleMediaKind::File, "$e:s", CYR, b"abc");
        assert_eq!(line["ok"], true);
        assert_eq!(line["event_id"], "$e:s");
        assert_eq!(line["kind"], "file");
        assert_eq!(line["name"], CYR);
        assert_eq!(line["size"], 3);
        assert_eq!(line["sha256"], "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
        assert_eq!(line.as_object().unwrap().len(), 6, "exactly the documented keys: {line}");
    }

    #[test]
    fn video_note_content_is_square_and_marked() {
        let up = json!({"url": "mxc://localhost/abc"});
        let (ty, c) = raw_media_content(ConsoleMediaKind::VideoNote, CYR, "", &up, "video/mp4", 99, Some((640, 480)), None).unwrap();
        assert_eq!(ty, "m.room.message");
        assert_eq!(c["msgtype"], "m.video");
        assert_eq!(c[VIDEO_NOTE_KEY], true);
        assert_eq!(c["info"]["w"], 480);
        assert_eq!(c["info"]["h"], 480);
        assert_eq!(c["info"]["mimetype"], "video/mp4");
        assert_eq!(c["url"], "mxc://localhost/abc");
        assert_eq!(c["body"], CYR);
        // no dims given: still square
        let (_, c) = raw_media_content(ConsoleMediaKind::VideoNote, "n.mp4", "", &up, "video/mp4", 1, None, Some(5000)).unwrap();
        assert_eq!(c["info"]["w"], c["info"]["h"]);
        assert_eq!(c["info"]["duration"], 5000);
        assert!(raw_media_content(ConsoleMediaKind::File, "n", "", &up, "x/y", 1, None, None).is_err());
    }

    #[test]
    fn sticker_content_has_type_url_or_file() {
        let (ty, c) = raw_media_content(ConsoleMediaKind::Sticker, "st.png", "", &json!({"url": "mxc://l/s"}), "image/png", 7, Some((64, 64)), None).unwrap();
        assert_eq!(ty, "m.sticker");
        assert_eq!(c["url"], "mxc://l/s");
        assert_eq!(c["info"]["w"], 64);
        assert!(c.get("msgtype").is_none());
        let enc = json!({"file": {"url": "mxc://l/e", "v": "v2"}});
        let (_, c) = raw_media_content(ConsoleMediaKind::Sticker, "st.png", "", &enc, "image/png", 7, None, None).unwrap();
        assert_eq!(c["file"]["url"], "mxc://l/e");
        assert!(c.get("url").is_none());
    }

    #[test]
    fn voice_info_asks_for_voice_and_duration() {
        let v: Value = serde_json::from_str(&app_info_json(ConsoleMediaKind::Voice, None, Some(4200))).unwrap();
        assert_eq!(v["is_voice"], true);
        assert_eq!(v["duration_ms"], 4200);
        let v: Value = serde_json::from_str(&app_info_json(ConsoleMediaKind::Audio, None, None)).unwrap();
        assert!(v.get("is_voice").is_none());
    }

    #[test]
    fn media_fields_read_plain_encrypted_voice_and_note() {
        let plain = json!({"type": "m.room.message", "content": {"msgtype": "m.file", "body": "cap", "filename": CYR,
            "url": "mxc://l/p", "info": {"mimetype": "application/pdf", "size": 12}}});
        let m = media_fields(&plain).unwrap();
        assert_eq!(m["url"], "mxc://l/p");
        assert!(m.get("file_url").is_none());
        assert_eq!(m["name"], CYR, "filename wins over the caption body");
        assert_eq!(m["size"], 12);
        assert_eq!(m["mimetype"], "application/pdf");
        assert_eq!(m["voice"], false);
        assert_eq!(m["video_note"], false);
        let enc = json!({"type": "m.room.message", "content": {"msgtype": "m.audio", "body": "v.ogg",
            "file": {"url": "mxc://l/e"}, "org.matrix.msc3245.voice": {}, "info": {"thumbnail_file": {}}}});
        let m = media_fields(&enc).unwrap();
        assert_eq!(m["file_url"], "mxc://l/e");
        assert!(m.get("url").is_none());
        assert_eq!(m["voice"], true);
        assert_eq!(m["has_thumbnail"], true);
        let note = json!({"type": "m.room.message", "content": {"msgtype": "m.video", "body": "n.mp4", "url": "mxc://l/n", "org.barechat.video_note": true}});
        assert_eq!(media_fields(&note).unwrap()["video_note"], true);
        let st = json!({"type": "m.sticker", "content": {"body": "s", "url": "mxc://l/s", "info": {}}});
        assert!(media_fields(&st).is_some());
        let text = json!({"type": "m.room.message", "content": {"msgtype": "m.text", "body": "hi"}});
        assert!(media_fields(&text).is_none());
    }

    #[test]
    fn view_items_gain_media_fields_and_keep_the_old_ones() {
        let events = vec![
            json!({"event_id": "$t", "sender": "@a:s", "origin_server_ts": 1, "type": "m.room.message",
                   "content": {"msgtype": "m.text", "body": "hi"}}),
            json!({"event_id": "$f", "sender": "@a:s", "origin_server_ts": 2, "type": "m.room.message",
                   "content": {"msgtype": "m.file", "body": CYR, "url": "mxc://l/p", "info": {"mimetype": "application/pdf", "size": 5}}}),
        ];
        let v = client_view_from_events(&events);
        let main = v["main"].as_array().unwrap();
        assert!(main[0].get("url").is_none() && main[0].get("voice").is_none(), "text items unchanged");
        let f = &main[1];
        for k in ["event_id", "sender", "sender_name", "ts", "type", "msgtype", "is_notice", "body", "formatted_body",
                  "edited", "in_reply_to", "mentions_user_ids", "reactions"] {
            assert!(f.get(k).is_some(), "existing field {k} kept");
        }
        assert_eq!(f["body"], CYR);
        assert_eq!(f["url"], "mxc://l/p");
        assert_eq!(f["name"], CYR);
        assert_eq!(f["size"], 5);
        assert_eq!(f["mimetype"], "application/pdf");
        assert_eq!(f["voice"], false);
    }

    #[test]
    fn out_name_cannot_escape_the_dir() {
        assert_eq!(safe_out_name(CYR), CYR);
        assert_eq!(safe_out_name("../../etc/passwd"), "passwd");
        assert_eq!(safe_out_name(".."), "media.bin");
        assert_eq!(safe_out_name(""), "media.bin");
    }

    // ---------- mock homeserver ----------

    type Rec = Arc<std::sync::Mutex<Vec<(String, String, Vec<u8>)>>>;
    type Handler = Arc<dyn Fn(&str, &str, &[u8]) -> Option<(u16, Vec<u8>)> + Send + Sync>;

    fn sync_body() -> String {
        let st = |ty: &str, content: Value, n: u32| json!({"content": content, "event_id": format!("$s{n}:localhost"),
            "origin_server_ts": 1_700_000_000_000i64 + n as i64, "sender": "@alice:localhost", "state_key": "", "type": ty});
        let mem = json!({"content": {"membership": "join", "displayname": "Alice"}, "event_id": "$m1:localhost",
            "origin_server_ts": 1_700_000_000_001i64, "sender": "@alice:localhost", "state_key": "@alice:localhost", "type": "m.room.member"});
        json!({"next_batch": "s1", "rooms": {"join": {ROOM: {
            "timeline": {"events": [], "limited": false},
            "state": {"events": [st("m.room.create", json!({"creator": "@alice:localhost", "room_version": "10"}), 1), mem,
                st("m.room.power_levels", json!({"users": {"@alice:localhost": 100}}), 4)]}}}}}).to_string()
    }

    async fn serve(listener: TcpListener, rec: Rec, handler: Handler) {
        loop {
            let Ok((mut sock, _)) = listener.accept().await else { return };
            let (rec, handler) = (rec.clone(), handler.clone());
            tokio::spawn(async move {
                let mut pending: Vec<u8> = Vec::new();
                let mut buf = vec![0u8; 65536];
                loop {
                    let hend = loop {
                        if let Some(i) = pending.windows(4).position(|w| w == b"\r\n\r\n") { break i + 4; }
                        match sock.read(&mut buf).await { Ok(0) | Err(_) => return, Ok(n) => pending.extend_from_slice(&buf[..n]) }
                    };
                    let head = String::from_utf8_lossy(&pending[..hend]).to_string();
                    let clen: usize = head.lines().find_map(|l| l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned()))
                        .and_then(|v| v.parse().ok()).unwrap_or(0);
                    while pending.len() < hend + clen {
                        match sock.read(&mut buf).await { Ok(0) | Err(_) => return, Ok(n) => pending.extend_from_slice(&buf[..n]) }
                    }
                    let body = pending[hend..hend + clen].to_vec();
                    pending.drain(..hend + clen);
                    let mut it = head.lines().next().unwrap_or("").split_whitespace();
                    let method = it.next().unwrap_or("").to_string();
                    let path = it.next().unwrap_or("").to_string();
                    rec.lock().unwrap().push((method.clone(), path.clone(), body.clone()));
                    let (status, out) = if let Some(r) = handler(&method, &path, &body) { r }
                    else if path.starts_with("/_matrix/client/v3/sync") { (200, sync_body().into_bytes()) }
                    else if path.contains("/versions") { (200, b"{\"versions\":[\"v1.1\"],\"unstable_features\":{}}".to_vec()) }
                    else if path.contains("/keys/upload") { (200, b"{\"one_time_key_counts\":{}}".to_vec()) }
                    else if path.contains("/keys/query") { (200, b"{\"device_keys\":{}}".to_vec()) }
                    else if method == "GET" && (path.contains("/state/") || path.contains("/account_data/") || path.contains("/pushrules")) {
                        (404, b"{\"errcode\":\"M_NOT_FOUND\",\"error\":\"not found\"}".to_vec()) }
                    else { (200, b"{}".to_vec()) };
                    let reason = match status { 200 => "OK", 404 => "Not Found", _ => "Error" };
                    let head = format!("HTTP/1.1 {status} {reason}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n", out.len());
                    if sock.write_all(head.as_bytes()).await.is_err() || sock.write_all(&out).await.is_err() { return; }
                }
            });
        }
    }

    async fn client_for(handler: Handler) -> (Client, Rec, tokio::task::JoinHandle<()>) {
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let url = format!("http://{}", listener.local_addr().unwrap());
        let rec: Rec = Arc::new(std::sync::Mutex::new(Vec::new()));
        let server = tokio::spawn(serve(listener, rec.clone(), handler));
        let client = make_client(&url, None, None).await.expect("client");
        client.restore_session(MatrixSession {
            meta: SessionMeta { user_id: UserId::parse("@alice:localhost").unwrap(), device_id: "CMDEV".into() },
            tokens: SessionTokens { access_token: "tok_cm".to_owned(), refresh_token: None },
        }).await.expect("restore");
        client.sync_once(SyncSettings::default().timeout(Duration::from_secs(1))).await.expect("sync");
        (client, rec, server)
    }

    fn tmp(tag: &str) -> std::path::PathBuf {
        let d = std::env::temp_dir().join(format!("bc_cm_{tag}_{}", std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    /// Handler for the send tests: upload -> mxc://localhost/up<n>, send -> $ev<n>.
    fn send_handler() -> Handler {
        let n = Arc::new(std::sync::atomic::AtomicU32::new(0));
        Arc::new(move |m, p, _b| {
            let i = n.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            if m == "GET" && p.contains("/media/v3/config") {
                return Some((200, b"{\"m.upload.size\":1000000000}".to_vec()));
            }
            if m == "POST" && p.contains("/media/v3/upload") {
                return Some((200, json!({"content_uri": "mxc://localhost/up0"}).to_string().into_bytes()));
            }
            if m == "PUT" && p.contains("/send/") {
                return Some((200, json!({"event_id": format!("$ev{i}:localhost")}).to_string().into_bytes()));
            }
            None
        })
    }

    fn sent_event(rec: &Rec) -> (String, Value) {
        let g = rec.lock().unwrap();
        let (_, p, b) = g.iter().find(|(m, p, _)| m == "PUT" && p.contains("/send/")).expect("a send request");
        (p.clone(), serde_json::from_slice(b).expect("send body is json"))
    }

    fn uploaded(rec: &Rec) -> Vec<u8> {
        let g = rec.lock().unwrap();
        g.iter().find(|(m, p, _)| m == "POST" && p.contains("/media/v3/upload")).expect("an upload").2.clone()
    }

    async fn send(kind: Option<ConsoleMediaKind>, name: &str, bytes: &[u8], opts: SendFileOpts) -> (Value, bool, Value, String, Vec<u8>) {
        let (client, rec, server) = client_for(send_handler()).await;
        let dir = tmp("send");
        let path = dir.join(name);
        std::fs::write(&path, bytes).unwrap();
        let mut opts = opts; opts.kind = kind;
        let (line, ok) = console_send_file(&client, ROOM, path.to_str().unwrap(), &opts).await.expect("send-file");
        let (p, ev) = sent_event(&rec);
        let up = uploaded(&rec);
        // the queue itself remembers the confirm, whatever became of its update
        let txn = p.split('?').next().and_then(|p| p.rsplit('/').next()).expect("txn in the send path");
        let room = client.get_room(&RoomId::parse(ROOM).unwrap()).expect("room");
        let known = room.send_queue().sent_event_id(txn.into()).map(|id| id.to_string());
        assert_eq!(known.as_deref(), line["event_id"].as_str(), "the queue lost the confirm of {p}");
        server.abort();
        let _ = std::fs::remove_dir_all(&dir);
        (line, ok, ev, p, up)
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn send_file_keeps_cyrillic_name_and_hashes_the_plaintext() {
        let bytes: Vec<u8> = (0..5000u32).map(|i| (i * 7 % 251) as u8).collect();
        let (line, ok, ev, path, up) = send(None, CYR, &bytes, SendFileOpts::default()).await;
        assert!(ok, "{line}");
        assert!(path.contains("/send/m.room.message/"), "{path}");
        assert_eq!(ev["msgtype"], "m.file");
        assert_eq!(ev["body"], CYR, "body is the file name exactly as given");
        assert_eq!(ev["url"], "mxc://localhost/up0", "plain room: content.url");
        assert!(ev.get("file").is_none());
        assert_eq!(up, bytes, "the plaintext went to the media repo (plain room)");
        assert_eq!(line["ok"], true);
        assert_eq!(line["kind"], "file");
        assert_eq!(line["name"], CYR);
        assert_eq!(line["size"], 5000);
        assert_eq!(line["sha256"], sha256_hex(&bytes));
        assert_eq!(line["sha256"], sha256_hex(&up));
        assert!(line["event_id"].as_str().unwrap().starts_with("$ev"));
        assert_eq!(line.as_object().unwrap().len(), 6);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn send_file_picks_kind_from_extension() {
        let (line, ok, ev, _, _) = send(None, "clip.mp4", b"\x00\x00\x00\x18ftypmp42tiny", SendFileOpts::default()).await;
        assert!(ok);
        assert_eq!(line["kind"], "video");
        assert_eq!(ev["msgtype"], "m.video");
        assert_eq!(ev["info"]["mimetype"], "video/mp4");
        let (line, _, ev, _, _) = send(None, "a.zip", b"PK\x03\x04zz", SendFileOpts::default()).await;
        assert_eq!(line["kind"], "file");
        assert_eq!(ev["msgtype"], "m.file");
        assert_eq!(ev["info"]["mimetype"], "application/zip");
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn send_voice_has_the_voice_marker_and_duration() {
        let opts = SendFileOpts { duration_ms: Some(4200), ..Default::default() };
        let (line, ok, ev, _, _) = send(Some(ConsoleMediaKind::Voice), "v.ogg", b"OggS-voice", opts).await;
        assert!(ok, "{line}");
        assert_eq!(line["kind"], "voice");
        assert_eq!(ev["msgtype"], "m.audio");
        assert!(ev.get(VOICE_KEY).is_some(), "msc3245 voice marker: {ev}");
        assert_eq!(ev["info"]["duration"], 4200);
        let (_, _, ev, _, _) = send(Some(ConsoleMediaKind::Audio), "v.ogg", b"OggS-voice", SendFileOpts::default()).await;
        assert!(ev.get(VOICE_KEY).is_none(), "plain audio is not voice");
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn send_video_note_is_a_square_video_with_the_marker() {
        let opts = SendFileOpts { dims: Some((640, 480)), ..Default::default() };
        let (line, ok, ev, path, up) = send(Some(ConsoleMediaKind::VideoNote), "круг.mp4", b"note-bytes", opts).await;
        assert!(ok, "{line}");
        assert_eq!(line["kind"], "video-note");
        assert!(path.contains("/send/m.room.message/"));
        assert_eq!(ev["msgtype"], "m.video");
        assert_eq!(ev[VIDEO_NOTE_KEY], true);
        assert_eq!(ev["info"]["w"], ev["info"]["h"]);
        assert_eq!(ev["body"], "круг.mp4");
        assert_eq!(line["sha256"], sha256_hex(&up));
    }

    #[test]
    fn prepare_media_send_reads_the_video_note_info_key() {
        let prep = |mime: &str, info: &str| prepare_media_send("n.mp4".into(), mime.into(), String::new(), String::new(),
            info.into(), String::new(), vec![1, 2, 3], None).unwrap();
        assert!(prep("video/mp4", r#"{"video_note":true,"width":480,"height":480}"#).note.is_some());
        assert!(prep("video/mp4", r#"{"width":480,"height":480}"#).note.is_none(), "no key, no note");
        assert!(prep("video/mp4", r#"{"video_note":false}"#).note.is_none());
        assert!(prep("audio/ogg", r#"{"video_note":true}"#).note.is_none(), "only m.video carries the flag");
        let n = prep("video/mp4", r#"{"video_note":true,"width":480,"height":480,"duration_ms":900}"#).note.unwrap();
        assert_eq!((n.dims, n.duration_ms), (Some((480, 480)), Some(900)));
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn plain_video_send_has_no_video_note_flag() {
        let (_, ok, ev, _, _) = send(Some(ConsoleMediaKind::Video), "v.mp4", b"vid", SendFileOpts::default()).await;
        assert!(ok);
        assert_eq!(ev["msgtype"], "m.video");
        assert!(ev.get(VIDEO_NOTE_KEY).is_none(), "{ev}");
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn send_sticker_is_an_m_sticker_event() {
        let png = [b"\x89PNG\r\n\x1a\n".as_slice(), &[0, 0, 0, 13], b"IHDR", &[0, 0, 0, 64, 0, 0, 0, 32], &[0u8; 20]].concat();
        let (line, ok, ev, path, _) = send(Some(ConsoleMediaKind::Sticker), "st.png", &png, SendFileOpts::default()).await;
        assert!(ok, "{line}");
        assert!(path.contains("/send/m.sticker/"), "{path}");
        assert_eq!(ev["url"], "mxc://localhost/up0");
        assert_eq!(ev["info"]["w"], 64);
        assert_eq!(ev["info"]["h"], 32);
        assert_eq!(line["kind"], "sticker");
    }

    // ---------- fetch-media ----------

    fn event_handler(ev: Value, media: Vec<u8>) -> Handler {
        Arc::new(move |m, p, _| {
            if m == "GET" && p.contains("/event/") { return Some((200, ev.to_string().into_bytes())); }
            if m == "GET" && p.contains("/media/") && p.contains("/download/") { return Some((200, media.clone())); }
            None
        })
    }

    fn file_event(content: Value) -> Value {
        json!({"event_id": "$f:localhost", "sender": "@alice:localhost", "origin_server_ts": 1_700_000_005_000i64,
               "room_id": ROOM, "type": "m.room.message", "content": content})
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn fetch_media_plain_writes_the_file_and_hashes_it() {
        let bytes: Vec<u8> = (0..3000u32).map(|i| (i % 253) as u8).collect();
        let ev = file_event(json!({"msgtype": "m.file", "body": CYR, "url": "mxc://localhost/abc", "info": {"mimetype": "application/pdf", "size": 3000}}));
        let (client, _rec, server) = client_for(event_handler(ev, bytes.clone())).await;
        let out = tmp("fetch");
        let line = console_fetch_media(&client, ROOM, "$f:localhost", out.to_str().unwrap()).await.expect("fetch ok");
        assert_eq!(line["ok"], true);
        assert_eq!(line["msgtype"], "m.file");
        assert_eq!(line["name"], CYR);
        assert_eq!(line["size"], 3000);
        assert_eq!(line["sha256"], sha256_hex(&bytes));
        assert_eq!(line["video_note"], false);
        assert_eq!(line["voice"], false);
        assert_eq!(line["has_thumbnail"], false);
        assert_eq!(std::fs::read(out.join(CYR)).unwrap(), bytes);
        // the line names the file actually written
        assert_eq!(line["path"], out.join(CYR).to_string_lossy().as_ref());
        server.abort();
        let _ = std::fs::remove_dir_all(&out);
    }

    // REQ-MEDIA-039/041: the plain-media download the shell used to make with
    // package:http and a bearer token it read itself now goes through the
    // core's client; the fetched bytes land in the named file and the
    // response's content type comes back to the caller.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn req_media_039_download_media_writes_the_file_and_returns_its_type() {
        let bytes: Vec<u8> = (0..2500u32).map(|i| (i * 13 % 251) as u8).collect();
        let (client, _rec, server) = client_for(event_handler(json!({}), bytes.clone())).await;
        let out = tmp("download");
        let dest = out.join("a.png");
        let (content_type, size) =
            crate::media::download_media_to_file(&client, "mxc://localhost/abc", dest.to_str().unwrap())
                .await
                .expect("download ok");
        // the mock homeserver answers every body as application/json
        assert_eq!(content_type.as_deref(), Some("application/json"));
        assert_eq!(size, bytes.len());
        assert_eq!(std::fs::read(&dest).unwrap(), bytes);
        server.abort();
        let _ = std::fs::remove_dir_all(&out);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn fetch_media_decrypts_an_encrypted_attachment() {
        let plain: Vec<u8> = (0..4000u32).map(|i| (i * 31 % 247) as u8).collect();
        let mut cur = Cursor::new(plain.clone());
        let mut enc = AttachmentEncryptor::new(&mut cur);
        let mut ct = Vec::new();
        enc.read_to_end(&mut ct).unwrap();
        let info = enc.finish();
        assert_ne!(ct, plain);
        let mut file = serde_json::to_value(&info).unwrap();
        file["url"] = json!("mxc://localhost/enc1");
        let ev = file_event(json!({"msgtype": "m.audio", "body": "v.ogg", "file": file, "org.matrix.msc3245.voice": {},
            "info": {"mimetype": "audio/ogg", "size": 4000}}));
        let (client, _rec, server) = client_for(event_handler(ev, ct)).await;
        let out = tmp("fetchenc");
        let line = console_fetch_media(&client, ROOM, "$f:localhost", out.to_str().unwrap()).await.expect("fetch ok");
        assert_eq!(line["sha256"], sha256_hex(&plain), "hash of the decrypted bytes");
        assert_eq!(line["voice"], true);
        assert_eq!(line["msgtype"], "m.audio");
        assert_eq!(std::fs::read(out.join("v.ogg")).unwrap(), plain);
        server.abort();
        let _ = std::fs::remove_dir_all(&out);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn fetch_media_reports_redacted_and_not_found_with_exit_2() {
        let red = json!({"event_id": "$f:localhost", "sender": "@alice:localhost", "origin_server_ts": 1, "room_id": ROOM,
            "type": "m.room.message", "content": {}, "unsigned": {"redacted_because": {"type": "m.room.redaction"}}});
        let (client, _rec, server) = client_for(event_handler(red, vec![])).await;
        let out = tmp("fetchred");
        let (line, code) = console_fetch_media(&client, ROOM, "$f:localhost", out.to_str().unwrap()).await.unwrap_err();
        assert_eq!((line["ok"].clone(), line["error"].clone(), code), (json!(false), json!("redacted"), 2));
        server.abort();
        let missing: Handler = Arc::new(|m, p, _| (m == "GET" && p.contains("/event/"))
            .then(|| (404, b"{\"errcode\":\"M_NOT_FOUND\",\"error\":\"Event not found.\"}".to_vec())));
        let (client, _rec, server) = client_for(missing).await;
        let (line, code) = console_fetch_media(&client, ROOM, "$nope:localhost", out.to_str().unwrap()).await.unwrap_err();
        assert_eq!((line["ok"].clone(), line["error"].clone(), code), (json!(false), json!("not_found"), 2));
        server.abort();
        let _ = std::fs::remove_dir_all(&out);
    }
}
// END_CONSOLE_MEDIA_TESTS
