// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! bc-console media verbs: `send-file` (every media kind) and `fetch-media`
//! (download, decrypt, hash). Lets the autobuild check media end to end with
//! no UI. The bytes go through the same core code the app uses:
//! `prepare_media_send` + `run_media_send` (SDK send queue, encrypted
//! attachment in an encrypted room), `upload_bytes_for_room` for the kinds the
//! SDK attachment builder cannot express (sticker, video note),
//! `fetch_media_bytes` + `AttachmentDecryptor` for the download.

use super::*;
use sha2::{Digest, Sha256};
use serde_json::{json, Value};

/// The unstable key marking a round "video circle" message.
pub const VIDEO_NOTE_KEY: &str = "org.barechat.video_note";
/// MSC3245 voice message marker.
pub const VOICE_KEY: &str = "org.matrix.msc3245.voice";

/// Confirmed-delivery budget for interactive console media sends. The outbox keeps
/// MEDIA_SEND_WAIT (its queueing default); the console waits longer so a confirmed
/// delivery is not reported as queued while the host is under load.
pub(crate) const CONSOLE_SEND_WAIT: Duration = Duration::from_secs(60);

/// One seam for the media send budget: an explicit --wait wins, otherwise the
/// load-absorbing console default.
pub(crate) fn send_wait_budget(explicit_wait_secs: Option<u64>) -> Duration {
    Duration::from_secs(explicit_wait_secs.unwrap_or(CONSOLE_SEND_WAIT.as_secs()))
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ConsoleMediaKind { File, Image, Video, Audio, Voice, VideoNote, Sticker }

impl ConsoleMediaKind {
    pub fn parse(s: &str) -> Option<Self> {
        Some(match s {
            "file" => Self::File, "image" => Self::Image, "video" => Self::Video,
            "audio" => Self::Audio, "voice" => Self::Voice,
            "video-note" => Self::VideoNote, "sticker" => Self::Sticker,
            _ => return None,
        })
    }
    pub fn as_str(self) -> &'static str {
        match self {
            Self::File => "file", Self::Image => "image", Self::Video => "video",
            Self::Audio => "audio", Self::Voice => "voice",
            Self::VideoNote => "video-note", Self::Sticker => "sticker",
        }
    }
}

fn ext_of(name: &str) -> String {
    match name.rsplit_once('.') {
        Some((stem, e)) if !stem.is_empty() => e.to_lowercase(),
        _ => String::new(),
    }
}

/// Media kind implied by a file name's extension (never voice, video-note or
/// sticker: those are always asked for explicitly).
pub fn kind_from_name(name: &str) -> ConsoleMediaKind {
    match ext_of(name).as_str() {
        "jpg" | "jpeg" | "png" | "gif" | "webp" | "bmp" | "heic" | "avif" => ConsoleMediaKind::Image,
        "mp4" | "m4v" | "mov" | "webm" | "mkv" | "avi" | "3gp" => ConsoleMediaKind::Video,
        "mp3" | "ogg" | "oga" | "opus" | "m4a" | "aac" | "wav" | "flac" => ConsoleMediaKind::Audio,
        _ => ConsoleMediaKind::File,
    }
}

/// MIME type implied by a file name's extension.
pub fn mime_from_name(name: &str) -> &'static str {
    match ext_of(name).as_str() {
        "jpg" | "jpeg" => "image/jpeg", "png" => "image/png", "gif" => "image/gif",
        "webp" => "image/webp", "bmp" => "image/bmp", "heic" => "image/heic", "avif" => "image/avif",
        "mp4" | "m4v" => "video/mp4", "mov" => "video/quicktime", "webm" => "video/webm",
        "mkv" => "video/x-matroska", "avi" => "video/x-msvideo", "3gp" => "video/3gpp",
        "mp3" => "audio/mpeg", "ogg" | "oga" | "opus" => "audio/ogg", "m4a" => "audio/mp4",
        "aac" => "audio/aac", "wav" => "audio/wav", "flac" => "audio/flac",
        "zip" => "application/zip", "pdf" => "application/pdf", "txt" => "text/plain",
        _ => "application/octet-stream",
    }
}

pub fn sha256_hex(bytes: &[u8]) -> String {
    Sha256::digest(bytes).iter().map(|b| format!("{b:02x}")).collect()
}

/// (width, height) from a PNG's IHDR chunk.
pub fn png_dims(b: &[u8]) -> Option<(u32, u32)> {
    if b.len() < 24 || &b[..8] != b"\x89PNG\r\n\x1a\n" { return None; }
    let w = u32::from_be_bytes([b[16], b[17], b[18], b[19]]);
    let h = u32::from_be_bytes([b[20], b[21], b[22], b[23]]);
    Some((w, h))
}

/// Everything `send-file` can be told besides room and path.
#[derive(Clone, Debug, Default)]
pub struct SendFileOpts {
    pub kind: Option<ConsoleMediaKind>,
    pub caption: String,
    pub mime: Option<String>,
    /// Voice / audio / video duration; optional.
    pub duration_ms: Option<u64>,
    /// (w, h); a video note is always made square (`min(w,h)` both ways).
    pub dims: Option<(u32, u32)>,
    pub thumb: Option<std::path::PathBuf>,
    /// Bound of the wait for the send to be confirmed.
    pub wait_secs: Option<u64>,
}

/// The `info_json` `prepare_media_send` reads (width, height, duration_ms, is_voice, video_note).
pub fn app_info_json(kind: ConsoleMediaKind, dims: Option<(u32, u32)>, duration_ms: Option<u64>) -> String {
    let mut v = json!({});
    if let Some((w, h)) = dims { v["width"] = json!(w); v["height"] = json!(h); }
    if let Some(d) = duration_ms { v["duration_ms"] = json!(d); }
    if kind == ConsoleMediaKind::Voice { v["is_voice"] = json!(true); }
    if kind == ConsoleMediaKind::VideoNote { v["video_note"] = json!(true); }
    v.to_string()
}

/// Side of a video note: square, taken from the given dims, default 384.
pub fn video_note_side(dims: Option<(u32, u32)>) -> u32 {
    dims.map(|(w, h)| w.min(h)).filter(|s| *s > 0).unwrap_or(384)
}

/// Content of an `m.video` video note or an `m.sticker`, built around the
/// upload result (`{"url":..}` or `{"file":{..}}`). `body` and `filename` are
/// the file's name exactly as given.
pub fn raw_media_content(
    kind: ConsoleMediaKind, name: &str, caption: &str, upload: &Value,
    mime: &str, size: u64, dims: Option<(u32, u32)>, duration_ms: Option<u64>,
) -> Result<(&'static str, Value), String> {
    let mut info = json!({"mimetype": mime, "size": size});
    let (ty, mut c) = match kind {
        ConsoleMediaKind::VideoNote => {
            let side = video_note_side(dims);
            info["w"] = json!(side); info["h"] = json!(side);
            if let Some(d) = duration_ms { info["duration"] = json!(d); }
            let body = if caption.is_empty() { name } else { caption };
            ("m.room.message", json!({"msgtype": "m.video", "body": body, "filename": name,
                                      VIDEO_NOTE_KEY: true, "info": info}))
        }
        ConsoleMediaKind::Sticker => {
            if let Some((w, h)) = dims { info["w"] = json!(w); info["h"] = json!(h); }
            ("m.sticker", json!({"body": name, "info": info}))
        }
        _ => return Err("raw content is only for video-note and sticker (video-note goes through media_send)".to_string()),
    };
    let Some(obj) = upload.as_object() else { return Err("upload result is not an object".to_string()) };
    for (k, v) in obj { c[k] = v.clone(); }
    Ok((ty, c))
}

/// The `send-file` result line for a confirmed send.
pub fn send_result_json(kind: ConsoleMediaKind, event_id: &str, name: &str, bytes: &[u8]) -> Value {
    json!({"ok": true, "event_id": event_id, "kind": kind.as_str(), "name": name,
           "size": bytes.len(), "sha256": sha256_hex(bytes)})
}

/// What the send queue knows about one queued send (all optional: nothing is
/// invented when the queue shows nothing).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct QueueState {
    /// The queue's own error text for this local id (wedged / failed send).
    pub error: Option<String>,
    /// `Some(true)` when the event content already carries the uploaded mxc.
    pub uploaded: Option<bool>,
    /// `Some(false)` when the room's send queue is disabled (a recoverable
    /// send error disables it).
    pub queue_enabled: Option<bool>,
    /// Where this send stands among the room's persisted requests.
    pub position: Option<QueuePosition>,
    /// The HTTP request observer's snapshot (`last requests: ...`).
    pub requests: Option<String>,
    /// How long the setup before the send took (queue enable, device refresh,
    /// recipient guard): not part of the idle bound, named so a slow one shows.
    pub setup: Option<Duration>,
}

/// One persisted send-queue request, reduced to what the position needs:
/// its transaction id, the event transaction an upload belongs to, wedged or not.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct QueuedReqInfo { pub txn: String, pub related_to: Option<String>, pub wedged: bool }

/// Place of one send in the room's persisted queue (the queue is FIFO and
/// skips wedged requests, so the first unwedged request is the one being sent).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct QueuePosition {
    /// Requests stored before the first request of this send.
    pub ahead: usize,
    /// How many of those are wedged (skipped by the queue).
    pub ahead_wedged: usize,
    /// This send's own request is stored (false once it is sent or while only a dependent).
    pub own_stored: bool,
    /// The first unwedged request of the queue is this send's own: it is the one on the wire.
    pub being_sent: bool,
}

/// Pure: the position of the send `local_id` (event txn) in `reqs` (queue order).
pub fn queue_position(reqs: &[QueuedReqInfo], local_id: &str) -> QueuePosition {
    let own = |r: &QueuedReqInfo| r.txn == local_id || r.related_to.as_deref() == Some(local_id);
    let idx = reqs.iter().position(own);
    let ahead_n = idx.unwrap_or(reqs.len());
    let ahead_wedged = reqs[..ahead_n].iter().filter(|r| r.wedged).count();
    let being_sent = idx.is_some_and(|i| reqs[..i].iter().all(|r| r.wedged) && !reqs[i].wedged);
    QueuePosition { ahead: ahead_n, ahead_wedged, own_stored: idx.is_some(), being_sent }
}

/// Reads the room's persisted requests in queue order.
async fn persisted_requests(client: &Client, room_id: &RoomId) -> Option<Vec<QueuedReqInfo>> {
    use matrix_sdk_base::store::QueuedRequestKind;
    let reqs = client.state_store().load_send_queue_requests(room_id).await.ok()?;
    Some(reqs.into_iter().map(|r| QueuedReqInfo {
        related_to: match &r.kind { QueuedRequestKind::MediaUpload { related_to, .. } => Some(related_to.to_string()), _ => None },
        wedged: r.is_wedged(),
        txn: r.transaction_id.to_string(),
    }).collect())
}

/// Reads the queue state of `local_id` in `room` (the echo's `send_error`,
/// whether the content already holds an mxc, whether the queue is enabled).
async fn queue_state_for(room: &Room, local_id: &str) -> QueueState {
    let mut st = QueueState::default();
    let queue = room.send_queue();
    st.queue_enabled = Some(queue.is_enabled());
    if let Some(reqs) = persisted_requests(&room.client(), room.room_id()).await {
        st.position = Some(queue_position(&reqs, local_id));
    }
    if let Ok((echoes, _u)) = queue.subscribe().await {
        for echo in echoes {
            if echo.transaction_id.as_str() != local_id { continue; }
            if let matrix_sdk::send_queue::LocalEchoContent::Event { serialized_event, send_error, .. } = echo.content {
                st.error = send_error.map(|e| format!("{e:?}"));
                let (raw, _ty) = serialized_event.raw();
                if let Ok(v) = raw.deserialize_as::<Value>() {
                    let has = v.get("url").and_then(|u| u.as_str()).map_or(false, |u| u.starts_with("mxc://"))
                        || v.pointer("/file/url").and_then(|u| u.as_str()).map_or(false, |u| u.starts_with("mxc://"));
                    st.uploaded = Some(has);
                }
            }
            break;
        }
    }
    st.requests = Some(crate::http_observer::recent_requests_line());
    st
}

/// The `send-file` result line for a send that is still queued after the
/// wait. Carries `error`: a short human cause (seconds since the send began,
/// the queue's error, upload state) so a failed peer call shows why.
pub fn queued_line(local_id: &str, elapsed: Duration, idle: Duration, st: &QueueState) -> Value {
    let mut msg = format!("send still queued: no progress for {} s, send ran {} s in all", idle.as_secs(), elapsed.as_secs());
    match &st.error {
        Some(e) => msg.push_str(&format!(", send-queue error: {}", e.chars().take(160).collect::<String>())),
        None => msg.push_str(", no send-queue error reported"),
    }
    match st.uploaded {
        Some(true) => msg.push_str(", upload finished"),
        Some(false) => msg.push_str(", upload not finished"),
        None => {}
    }
    if st.queue_enabled == Some(false) { msg.push_str(", room send queue disabled"); }
    if let Some(p) = &st.position {
        if !p.own_stored {
            msg.push_str(&format!(", own request not in the persisted queue ({} request(s) stored)", p.ahead));
        } else {
            msg.push_str(&format!(", {} request(s) ahead in the persisted queue ({} wedged), this request {}",
                p.ahead, p.ahead_wedged, if p.being_sent { "is being sent" } else { "is waiting behind an earlier one" }));
        }
    }
    if let Some(d) = st.setup { msg.push_str(&format!(", setup before the send took {} ms", d.as_millis())); }
    // The SDK send queue keeps its last step private; the HTTP request observer
    // shows what the core is really doing on the wire instead.
    match &st.requests {
        Some(r) => { msg.push_str(", "); msg.push_str(r); }
        None => msg.push_str(", last requests: observer not installed"),
    }
    json!({"ok": false, "queued": true, "local_id": local_id, "error": msg})
}

/// `send-file`: reads `path`, sends it as `opts.kind` (default from the
/// extension) and returns the one result line. `Ok((json, confirmed))`;
/// `confirmed == false` means the send is still queued (`{"ok":false,"queued":true,..}`).
async fn console_send_file_inner(
    client: &Client, room_id: &str, path: &str, opts: &SendFileOpts, wait: Duration,
) -> Result<(Value, bool), String> {
    let rid = RoomId::parse(room_id).map_err(|e| e.to_string())?;
    let room = client.get_room(&rid).ok_or_else(|| format!("room not found locally: {room_id}"))?;
    let name = std::path::Path::new(path).file_name()
        .and_then(|n| n.to_str()).ok_or("file name is not valid UTF-8")?.to_owned();
    let data = std::fs::read(path).map_err(|e| format!("cannot read file: {e}"))?;
    let kind = opts.kind.unwrap_or_else(|| kind_from_name(&name));
    let mime = opts.mime.clone().unwrap_or_else(|| mime_from_name(&name).to_owned());
    let dims = opts.dims.or_else(|| png_dims(&data));
    let acct = AccountState::shared();
    // Not a bare enable: a room queue stopped by an outage holds requests that
    // would be encrypted on the old session the moment it is woken.
    let setup_began = std::time::Instant::now();
    crate::e2ee_guard::enable_send_queue(&acct, client, false).await;
    ensure_recipient_devices_fresh(&acct, &room).await;
    let pre_setup = setup_began.elapsed();
    match kind {
        ConsoleMediaKind::Sticker => {
            let upload = upload_bytes_for_room(client, &room, data.clone(), mime.clone(), name.clone()).await?;
            let upload: Value = serde_json::from_str(&upload).map_err(|e| e.to_string())?;
            let (ty, content) = raw_media_content(kind, &name, &opts.caption, &upload, &mime,
                data.len() as u64, dims, opts.duration_ms)?;
            // The app's own event send (guard, send queue, bounded wait): no
            // second, direct send_raw implementation here.
            let queue_room = room.clone();
            let started = std::time::Instant::now();
            match crate::timeline::send_event_cancellable(&acct, &room, ty, content, None, None).await? {
                Some(crate::SendOutcome::Sent(event_id)) => Ok((send_result_json(kind, &event_id, &name, &data), true)),
                Some(crate::SendOutcome::Queued(local_id)) => {
                    let mut st = queue_state_for(&queue_room, &local_id).await;
                    st.setup = Some(pre_setup);
                    // The text wait has a fixed deadline: the whole wait passed
                    // without this send being confirmed.
                    let elapsed = started.elapsed();
                    Ok((queued_line(&local_id, elapsed, elapsed, &st), false))
                }
                Some(crate::SendOutcome::Failed(_, e)) => Err(e),
                None => Err("send cancelled".to_string()),
            }
        }
        _ => {
            let thumb = match &opts.thumb {
                Some(p) => Some(std::fs::read(p).map_err(|e| format!("cannot read thumbnail: {e}"))?),
                None => None,
            };
            let thumb_mime = opts.thumb.as_ref().and_then(|p| p.to_str())
                .map(|p| mime_from_name(p).to_owned()).unwrap_or_default();
            let info = app_info_json(kind, dims, opts.duration_ms);
            let args = prepare_media_send(name.clone(), mime, opts.caption.clone(), String::new(),
                info, thumb_mime, data.clone(), thumb)?;
            let started = std::time::Instant::now();
            let queue_room = room.clone();
            match run_media_send(acct, room, args, wait, Duration::ZERO).await? {
                MediaSendOutcome::Sent(event_id, _) => Ok((send_result_json(kind, &event_id, &name, &data), true)),
                MediaSendOutcome::Queued(local_id, idle, guard) => {
                    let elapsed = started.elapsed();
                    let mut st = queue_state_for(&queue_room, &local_id).await;
                    st.setup = Some(pre_setup + guard);
                    Ok((queued_line(&local_id, elapsed, idle, &st), false))
                }
                MediaSendOutcome::Failed(_, e) => Err(e),
                MediaSendOutcome::Cancelled => Err("send cancelled".to_string()),
            }
        }
    }
}

/// `send-file`: reads `path`, sends it as `opts.kind` (default from the
/// extension) and returns the one result line. `Ok((json, confirmed))`;
/// `confirmed == false` means the send is still queued (`{"ok":false,"queued":true,..}`).
pub async fn console_send_file(
    client: &Client, room_id: &str, path: &str, opts: &SendFileOpts,
) -> Result<(Value, bool), String> {
    console_send_file_inner(client, room_id, path, opts, send_wait_budget(opts.wait_secs)).await
}

/// `offline-send`: hand the file to the send queue and return at once, unless
/// the caller asks for a bounded wait with `--wait`. Unlike `send-file` a send
/// still queued after the wait is reported as ok with the local queue id
/// (event_id) and `queued: true`; the default wait is zero.
pub async fn console_offline_send(
    client: &Client, room_id: &str, path: &str, opts: &SendFileOpts,
) -> Result<Value, String> {
    let name = std::path::Path::new(path).file_name()
        .and_then(|n| n.to_str()).ok_or("file name is not valid UTF-8")?.to_owned();
    let data = std::fs::read(path).map_err(|e| format!("cannot read file: {e}"))?;
    let kind = opts.kind.unwrap_or_else(|| kind_from_name(&name));
    let wait = opts.wait_secs.map(Duration::from_secs).unwrap_or(Duration::ZERO);
    let (line, confirmed) = console_send_file_inner(client, room_id, path, opts, wait).await?;
    if confirmed {
        return Ok(line);
    }
    let event_id = line.get("local_id").and_then(|v| v.as_str()).unwrap_or("").to_owned();
    Ok(offline_send_result_json(&event_id, kind, &name, &data, true))
}

// ───────────────────────── reading media events ─────────────────────────

fn is_media_event(ty: &str, content: &Value) -> bool {
    ty == "m.sticker"
        || (ty == "m.room.message"
            && matches!(content.get("msgtype").and_then(|v| v.as_str()),
                        Some("m.image" | "m.video" | "m.audio" | "m.file")))
}

/// Media facts of a raw event: `None` unless it is an image, video, audio,
/// file or sticker event. Keys: `url` (plain) or `file_url` (encrypted),
/// `mimetype`, `size`, `name`, `video_note`, `voice`, `has_thumbnail`.
pub fn media_fields(ev: &Value) -> Option<serde_json::Map<String, Value>> {
    let ty = ev.get("type").and_then(|v| v.as_str()).unwrap_or("");
    let content = ev.get("content")?;
    if !is_media_event(ty, content) { return None; }
    let mut m = serde_json::Map::new();
    if let Some(u) = content.get("url").and_then(|v| v.as_str()) { m.insert("url".into(), json!(u)); }
    if let Some(u) = content.pointer("/file/url").and_then(|v| v.as_str()) { m.insert("file_url".into(), json!(u)); }
    m.insert("mimetype".into(), content.pointer("/info/mimetype").cloned().unwrap_or(Value::Null));
    m.insert("size".into(), content.pointer("/info/size").cloned().unwrap_or(Value::Null));
    let name = content.get("filename").and_then(|v| v.as_str())
        .or_else(|| content.get("body").and_then(|v| v.as_str()));
    m.insert("name".into(), name.map_or(Value::Null, |n| json!(n)));
    m.insert("video_note".into(), json!(content.get(VIDEO_NOTE_KEY).and_then(|v| v.as_bool()) == Some(true)));
    m.insert("voice".into(), json!(content.get(VOICE_KEY).is_some()));
    m.insert("has_thumbnail".into(), json!(content.pointer("/info/thumbnail_url").is_some()
        || content.pointer("/info/thumbnail_file").is_some()));
    Some(m)
}

/// Adds the media fields to a `view` item. Only media events get them.
pub fn add_media_fields(item: &mut Value, ev: &Value) {
    if let Some(m) = media_fields(ev) {
        for (k, v) in m { item[k] = v; }
    }
}

/// A file name that is safe to join onto an output dir: the last path
/// component of what the sender wrote, never empty, never `.`/`..`.
pub fn safe_out_name(name: &str) -> String {
    let last = name.rsplit(['/', '\\']).next().unwrap_or("");
    match last.trim() {
        "" | "." | ".." => "media.bin".to_owned(),
        s => s.replace('\0', "_"),
    }
}

fn is_redacted_raw(ev: &Value) -> bool {
    ev.pointer("/unsigned/redacted_because").is_some()
        || (ev.get("type").and_then(|t| t.as_str()) == Some("m.room.message")
            && ev.get("content").and_then(|c| c.as_object()).map_or(true, |o| o.is_empty()))
}

/// The `offline-send` result line: file was handed to the send queue without
/// waiting for server confirmation. `event_id` is the confirmed id when the
/// server answered within the (zero) wait, otherwise the local queue id.
pub fn offline_send_result_json(event_id: &str, kind: ConsoleMediaKind, name: &str, bytes: &[u8], queued: bool) -> Value {
    json!({"ok": true, "event_id": event_id, "kind": kind.as_str(), "name": name,
           "size": bytes.len(), "sha256": sha256_hex(bytes), "queued": queued})
}

/// The `saved-file-sha` result line: reads a file and prints its sha256 hash.
pub fn saved_file_sha_result_json(path: &std::path::Path, sha256: &str) -> Value {
    json!({"ok": true, "path": path.to_string_lossy(), "sha256": sha256})
}

/// The success line of `fetch-media`; `path` is the file actually written.
pub fn fetch_ok_json(event_id: &str, msgtype: &str, name: &str, bytes: &[u8], dest: &std::path::Path,
                     fields: &serde_json::Map<String, Value>) -> Value {
    json!({
        "ok": true, "event_id": event_id, "msgtype": msgtype, "name": name,
        "size": bytes.len(), "sha256": sha256_hex(bytes), "path": dest.to_string_lossy(),
        "video_note": fields["video_note"], "voice": fields["voice"], "has_thumbnail": fields["has_thumbnail"],
    })
}

/// Result of `fetch-media`: `Ok(line)` with exit 0, `Err((line, code))` otherwise.
pub type FetchResult = Result<Value, (Value, i32)>;

fn fetch_err(error: &str, detail: &str, code: i32) -> (Value, i32) {
    let mut v = json!({"ok": false, "error": error});
    if !detail.is_empty() { v["detail"] = json!(detail); }
    (v, code)
}

/// `fetch-media`: reads the event, downloads (decrypting when it is an
/// encrypted attachment), writes `<out_dir>/<name>` and returns the facts
/// incl. the sha256 of the plaintext bytes written.
pub async fn console_fetch_media(client: &Client, room_id: &str, event_id: &str, out_dir: &str) -> FetchResult {
    let rid = RoomId::parse(room_id).map_err(|e| fetch_err("bad_room_id", &e.to_string(), 1))?;
    let eid = ruma::EventId::parse(event_id).map_err(|e| fetch_err("bad_event_id", &e.to_string(), 1))?;
    let room = client.get_room(&rid).ok_or_else(|| fetch_err("room_not_found", room_id, 1))?;
    let mut ev = Value::Null;
    // The room key may arrive in a later sync than the event: retry a few times.
    for attempt in 0..5 {
        ev = match room.event(&eid, None).await {
            Ok(got) => raw_event_value(&got),
            Err(e) => {
                let t = e.to_string();
                if t.contains("M_UNRECOGNIZED") {
                    // A homeserver without GET /event: look in the latest page of /messages.
                    let page = console_fetch_raw(&room, 200).await.map_err(|e| fetch_err("event_fetch_failed", &e, 1))?;
                    match page.into_iter().find(|v| v.get("event_id").and_then(|x| x.as_str()) == Some(event_id)) {
                        Some(v) => v,
                        None => return Err(fetch_err("not_found", "not in the last 200 events (server has no /event)", 2)),
                    }
                } else if t.contains("M_NOT_FOUND") {
                    return Err(fetch_err("not_found", &t, 2));
                } else { return Err(fetch_err("event_fetch_failed", &t, 1)); }
            }
        };
        if ev.get("type").and_then(|t| t.as_str()) != Some("m.room.encrypted") || is_redacted_raw(&ev) { break; }
        if attempt < 4 {
            let _ = client.sync_once(matrix_sdk::config::SyncSettings::default().timeout(Duration::from_secs(2))).await;
        }
    }
    if is_redacted_raw(&ev) { return Err(fetch_err("redacted", "", 2)); }
    let ty = ev.get("type").and_then(|t| t.as_str()).unwrap_or("").to_owned();
    if ty == "m.room.encrypted" { return Err(fetch_err("undecryptable", "room key not available", 1)); }
    let Some(fields) = media_fields(&ev) else { return Err(fetch_err("not_media", &ty, 1)) };
    let content = ev.get("content").cloned().unwrap_or(Value::Null);
    let msgtype = if ty == "m.sticker" { "m.sticker".to_owned() }
        else { content.get("msgtype").and_then(|v| v.as_str()).unwrap_or("").to_owned() };

    let bytes = if let Some(file) = content.get("file") {
        let file: EncryptedFile = serde_json::from_value(file.clone()).map_err(|e| fetch_err("bad_file", &e.to_string(), 1))?;
        let ciphertext = fetch_media_bytes(client, file.url.as_str()).await.map_err(|e| fetch_err("download_failed", &e, 1))?;
        let info: MediaEncryptionInfo = file.into();
        let mut cursor = Cursor::new(ciphertext);
        let mut dec = AttachmentDecryptor::new(&mut cursor, info).map_err(|e| fetch_err("decrypt_failed", &e.to_string(), 1))?;
        let mut plain = Vec::new();
        dec.read_to_end(&mut plain).map_err(|e| fetch_err("decrypt_failed", &e.to_string(), 1))?;
        plain
    } else if let Some(url) = content.get("url").and_then(|v| v.as_str()) {
        fetch_media_bytes(client, url).await.map_err(|e| fetch_err("download_failed", &e, 1))?
    } else {
        return Err(fetch_err("no_media_source", "", 1));
    };

    let name = fields.get("name").and_then(|v| v.as_str()).unwrap_or("media.bin").to_owned();
    std::fs::create_dir_all(out_dir).map_err(|e| fetch_err("write_failed", &e.to_string(), 1))?;
    let dest = std::path::Path::new(out_dir).join(safe_out_name(&name));
    std::fs::write(&dest, &bytes).map_err(|e| fetch_err("write_failed", &e.to_string(), 1))?;
    Ok(fetch_ok_json(event_id, &msgtype, &name, &bytes, &dest, &fields))
}

