// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

/// REQ-CHAT-064/065's own recorded gap ("media/voice sends still go through
/// their own upload+send path, unchanged by this fix"): routes media/voice
/// through matrix-sdk's persisted `RoomSendQueue::send_attachment` (the
/// vendored matrix-sdk 0.18.0 crate, src/send_queue/upload.rs) instead of the
/// old two-step `barechat_upload_media_for_room` + `barechat_send_message`.
/// `send_attachment`'s own FIRST step, `cache_media` ->
/// `media_store.add_media_content(...)`, durably writes the attachment bytes
/// to the client's disk-backed `SqliteMediaStore` BEFORE anything is queued
/// or any network call is made — the same "durable write before any network
/// attempt" property `barechat_send_message` already relies on for
/// `send_raw`. Its own background `sending_task` decides plain-vs-encrypted
/// the same way this codebase's `upload_bytes_for_room` (above) does —
/// `room.latest_encryption_state().is_encrypted()` picks between a real
/// encrypted upload and a plain one — so an attachment sent into an
/// encrypted room is still genuinely non-plaintext on the wire; this never
/// bypasses or double-encrypts what `upload_bytes_for_room`'s hand-rolled
/// `AttachmentEncryptor` path used to do alone.
///
/// msgtype is NOT a parameter: matrix-sdk derives it purely from
/// `mime_type`'s top-level type (image/audio/video/else-file — see
/// `Room::make_attachment_type`'s `make_media_type!` macro, room/mod.rs),
/// which matches every existing call site's own explicit msgtype choice
/// (checked against chat_view.dart's image/video/GIF/file picker paths and
/// voice_usecase.dart's voice sends — every one already passes a
/// `mime_type` whose top-level type agrees with the `msgtype` string it used
/// to pass straight to `barechat_send_message`).
///
/// `info_json` (`{"width","height","duration_ms","is_voice","thumb_width",
/// "thumb_height"}`, all optional) carries the type-specific metadata this
/// app already extracts client-side. `is_voice` selects
/// `AttachmentInfo::Voice` over `AttachmentInfo::Audio` so the
/// `org.matrix.msc3245.voice_message` marker matches what
/// voice_usecase.dart's own content used to set by hand. A JSON blob rather
/// than one param per field, since the known fields differ by mime type.
///
/// `reply_event_id` (empty = no reply) becomes a real `Reply` via
/// `AttachmentConfig::reply` — note this is NOT byte-identical to
/// `ChatController.replyContent()`'s old manual
/// `{"m.relates_to":{"m.in_reply_to":{"event_id":...}}}` splice: matrix-sdk's
/// `Room::make_reply_event` fetches the target event and attaches
/// spec-correct rich-reply fallback metadata, which is a strictly more
/// correct/interoperable reply shape, not a behavior regression.
/// `EnforceThread::Unthreaded`/`AddMentions::No` match this app's previous
/// behavior exactly (no thread relation, no extra mentions beyond the room's
/// own — media replies never set additional mentions before this fix
/// either).
///
/// Same bounded (20s) wait / `{"event_id":...}` / `{"queued":true,
/// "local_id":...}` / `{"error":...}` contract as `barechat_send_message` —
/// see that function's own doc comment for the reasoning.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_send_media(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    data: *const u8,
    len: i32,
    mime_type: *const c_char,
    filename: *const c_char,
    caption: *const c_char,
    reply_event_id: *const c_char,
    info_json: *const c_char,
    thumb_data: *const u8,
    thumb_len: i32,
    thumb_mime: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let room = match room_or_string(bc, ffi_core::cstr_arg!(bc, room_id)) { Ok(r) => r, Err(e) => return e };
    let mime_str = ffi_core::cstr_arg!(bc, mime_type).to_owned();
    let fname = ffi_core::cstr_arg!(bc, filename).to_owned();
    let caption_str = ffi_core::cstr_arg!(bc, caption).to_owned();
    let reply_id_str = ffi_core::cstr_arg!(bc, reply_event_id).to_owned();
    let info_str = ffi_core::cstr_arg!(bc, info_json).to_owned();
    let thumb_mime_str = ffi_core::cstr_arg!(bc, thumb_mime).to_owned();
    let data_vec = unsafe { std::slice::from_raw_parts(data, len.max(0) as usize) }.to_vec();
    let thumb_vec: Option<Vec<u8>> = if thumb_len > 0 && !thumb_data.is_null() {
        Some(unsafe { std::slice::from_raw_parts(thumb_data, thumb_len as usize) }.to_vec())
    } else { None };
    let args = match prepare_media_send(
        fname,
        mime_str,
        caption_str,
        reply_id_str,
        info_str,
        thumb_mime_str,
        data_vec,
        thumb_vec,
    ) {
        Ok(a) => a,
        Err(e) => return err_json(&e),
    };
    match bc.rt.block_on(run_media_send(bc.account.clone(), room, args, MEDIA_SEND_WAIT, Duration::ZERO)) {
        Ok(o) => to_c_string(&media_outcome_json(o)),
        Err(e) => { set_err(bc, &e); err_json(&e) }
    }
}

/// Non-blocking twin of `barechat_send_media`: copies `data`/`thumb_data`
/// into owned buffers BEFORE returning (they point into the caller's memory,
/// which the caller frees right after this returns, while the job runs
/// later), returns 0 at once and runs the upload + bounded wait as a job
/// under `op` (unique per call), polled with `barechat_job_poll`. The result
/// is the JSON `barechat_send_media` returns (`{"event_id","content"}` or
/// `{"queued":true,"local_id"}`); any failure is the job error text the
/// blocking call carried in `{"error": ...}`.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_send_media_start(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    data: *const u8,
    len: i32,
    mime_type: *const c_char,
    filename: *const c_char,
    caption: *const c_char,
    reply_event_id: *const c_char,
    info_json: *const c_char,
    thumb_data: *const u8,
    thumb_len: i32,
    thumb_mime: *const c_char,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let op_name = unsafe { cstr(op) }.to_owned();
    // Owned copies first: nothing below may touch the caller's pointers
    // after this function returns.
    let data_vec = if data.is_null() { Vec::new() }
        else { unsafe { std::slice::from_raw_parts(data, len.max(0) as usize) }.to_vec() };
    let thumb_vec: Option<Vec<u8>> = if thumb_len > 0 && !thumb_data.is_null() {
        Some(unsafe { std::slice::from_raw_parts(thumb_data, thumb_len as usize) }.to_vec())
    } else { None };
    let room = match room_or_text(bc, ffi_core::cstr_arg!(bc, room_id)) {
        Ok(r) => r, Err(e) => return start_failed_job(bc, &op_name, e),
    };
    let args = match prepare_media_send(
        ffi_core::cstr_arg!(bc, filename).to_owned(),
        ffi_core::cstr_arg!(bc, mime_type).to_owned(),
        ffi_core::cstr_arg!(bc, caption).to_owned(),
        ffi_core::cstr_arg!(bc, reply_event_id).to_owned(),
        ffi_core::cstr_arg!(bc, info_json).to_owned(),
        ffi_core::cstr_arg!(bc, thumb_mime).to_owned(),
        data_vec,
        thumb_vec,
    ) {
        Ok(a) => a,
        Err(e) => return start_failed_job(bc, &op_name, e),
    };
    let (wait, pause) = media_send_limits(&op_name);
    let account = bc.account.clone();
    spawn_async_job(bc, &op_name, async move {
        run_media_send(account, room, args, wait, pause).await.map(media_outcome_json)
    })
}

/// Everything a media send needs once the caller's strings and buffers are
/// parsed: shared by the blocking `barechat_send_media` and the job-based
/// `barechat_send_media_start`. Error texts are the ones the blocking call
/// always returned.
pub(crate) struct MediaSendArgs {
    pub(crate) fname: String,
    pub(crate) mime: Mime,
    pub(crate) data: Vec<u8>,
    pub(crate) config: AttachmentConfig,
}

#[allow(clippy::too_many_arguments)]
pub(crate) fn prepare_media_send(
    fname: String,
    mime_str: String,
    caption_str: String,
    reply_id_str: String,
    info_str: String,
    thumb_mime_str: String,
    data_vec: Vec<u8>,
    thumb_vec: Option<Vec<u8>>,
) -> Result<MediaSendArgs, String> {
    let mime: Mime = match mime_str.parse() {
        Ok(m) => m,
        Err(_) => return Err("invalid mime type".to_string()),
    };

    #[derive(serde::Deserialize, Default)]
    #[serde(default)]
    struct MediaInfoJson {
        width: Option<u32>,
        height: Option<u32>,
        duration_ms: Option<u64>,
        is_voice: bool,
        thumb_width: Option<u32>,
        thumb_height: Option<u32>,
    }
    let info: MediaInfoJson = serde_json::from_str(&info_str).unwrap_or_default();
    let size = UInt::new(data_vec.len() as u64);
    let zero = UInt::new(0).expect("0 is always a valid UInt");

    let attachment_info = match mime.type_() {
        mime::IMAGE => Some(AttachmentInfo::Image(BaseImageInfo {
            width: info.width.and_then(|w| UInt::new(w as u64)),
            height: info.height.and_then(|h| UInt::new(h as u64)),
            size,
            blurhash: None,
            is_animated: None,
        })),
        mime::VIDEO => Some(AttachmentInfo::Video(BaseVideoInfo {
            duration: info.duration_ms.map(Duration::from_millis),
            width: info.width.and_then(|w| UInt::new(w as u64)),
            height: info.height.and_then(|h| UInt::new(h as u64)),
            size,
            blurhash: None,
        })),
        mime::AUDIO => {
            let base = BaseAudioInfo {
                duration: info.duration_ms.map(Duration::from_millis),
                size,
                waveform: None,
            };
            Some(if info.is_voice { AttachmentInfo::Voice(base) } else { AttachmentInfo::Audio(base) })
        }
        _ => Some(AttachmentInfo::File(BaseFileInfo { size })),
    };

    let thumbnail = thumb_vec.map(|bytes| {
        let tm: Mime = thumb_mime_str.parse().unwrap_or(mime::IMAGE_JPEG);
        Thumbnail {
            size: UInt::new(bytes.len() as u64).unwrap_or(zero),
            width: info.thumb_width.and_then(|w| UInt::new(w as u64)).unwrap_or(zero),
            height: info.thumb_height.and_then(|h| UInt::new(h as u64)).unwrap_or(zero),
            data: bytes,
            content_type: tm,
        }
    });

    let caption_content = if caption_str.is_empty() {
        None
    } else {
        Some(TextMessageEventContent::plain(caption_str))
    };

    let reply = if reply_id_str.is_empty() {
        None
    } else {
        match <&ruma::EventId>::try_from(reply_id_str.as_str()) {
            Ok(event_id) => Some(AttachmentReply {
                event_id: event_id.to_owned(),
                enforce_thread: EnforceThread::Unthreaded,
                add_mentions: AddMentions::No,
            }),
            Err(_) => return Err("invalid reply_event_id".to_string()),
        }
    };

    let mut config = AttachmentConfig::new().caption(caption_content).reply(reply);
    if let Some(info) = attachment_info { config = config.info(info); }
    if thumbnail.is_some() { config = config.thumbnail(thumbnail); }
    Ok(MediaSendArgs { fname, mime, data: data_vec, config })
}

/// Bound of the wait for a media send to be confirmed.
pub(crate) const MEDIA_SEND_WAIT: Duration = Duration::from_secs(20);
/// Test-only per-op override: (wait ms, setup pause ms), keyed by op name so
/// concurrent tests do not see each other's values.
#[cfg(test)]
pub(crate) static MEDIA_TEST_OVERRIDE: std::sync::Mutex<Vec<(String, u64, u64)>> = std::sync::Mutex::new(Vec::new());
pub(crate) fn media_send_limits(_op: &str) -> (Duration, Duration) {
    #[cfg(test)]
    if let Some((_, w, p)) = MEDIA_TEST_OVERRIDE.lock().unwrap().iter().find(|(o, _, _)| o == _op) {
        return (Duration::from_millis(*w), Duration::from_millis(*p));
    }
    (MEDIA_SEND_WAIT, Duration::ZERO)
}

/// The media wait bound, fixed at job start. Time is passed in, so the rule
/// "count from the start, not from after setup" is testable without a clock.
#[derive(Clone, Copy)]
pub(crate) struct MediaWaitBudget { deadline: tokio::time::Instant }
impl MediaWaitBudget {
    pub(crate) fn start(now: tokio::time::Instant, wait: Duration) -> Self { Self { deadline: now + wait } }
    pub(crate) fn remaining(&self, now: tokio::time::Instant) -> Duration { self.deadline.saturating_duration_since(now) }
}

/// Starts the wait bound, then runs the setup pause; the bound is fixed before
/// the pause, so it is already (partly) spent when this returns.
pub(crate) async fn media_wait_begin(wait: Duration, setup_pause: Duration) -> MediaWaitBudget {
    let budget = MediaWaitBudget::start(tokio::time::Instant::now(), wait);
    if !setup_pause.is_zero() { tokio::time::sleep(setup_pause).await; }
    budget
}

/// The durable send-queue upload plus bounded (20 s) wait, as an async fn so
/// the blocking call can `block_on` it and the `_start` twin can spawn it.
pub(crate) async fn run_media_send(state: Arc<AccountState>, room: Room, args: MediaSendArgs, wait: Duration, setup_pause: Duration) -> Result<MediaSendOutcome, String> {
    let MediaSendArgs { fname, mime, data: data_vec, config } = args;
    // The 20 s bound is for the whole call: measured from here, not from after
    // the setup below, so a slow setup (device refresh, queue subscribe, local
    // cache write) cannot push the result past the caller's own 20 s window.
    let budget = media_wait_begin(wait, setup_pause).await;
        // REQ-E2EE-016: same "make sure device lists are fresh before
        // queueing" fix barechat_send_message already applies — now via the
        // local-only encryption_state() check (see ensure_recipient_devices_
        // fresh's own doc comment for the regression this fixed).
        ensure_recipient_devices_fresh(&state, &room).await;
        let queue = room.send_queue();
        let (_, mut updates) = queue.subscribe().await.map_err(|e| e.to_string())?;
        let _send_handle = queue
            .send_attachment(fname, mime, data_vec, config)
            .await
            .map_err(|e| e.to_string())?;

        // `SendHandle` doesn't expose its own transaction id publicly (same
        // as barechat_send_message's send_raw); `updates` was subscribed
        // BEFORE calling send_attachment above, so its NewLocalEvent can't
        // be missed.
        let txn_id = loop {
            match updates.recv().await {
                Ok(RoomSendQueueUpdate::NewLocalEvent(echo)) => break echo.transaction_id,
                Ok(_) => continue,
                Err(_) => return Err("failed to observe the queued send".to_string()),
            }
        };

        // Unlike barechat_send_message, the caller (chat_controller.dart's
        // sendMedia) needs the FINAL event content (the real mxc `url`/`file`
        // and `info`, not the local-file placeholder queued above) to render
        // the confirmed bubble immediately — mergeIncomingEvents (that
        // file's own doc comment) never replaces an event id it already
        // knows, so a bubble with no content would stay contentless forever,
        // not just until the next sync tick. `send_attachment`'s background
        // upload patches the queued local echo's content in place once the
        // upload finishes (`update_media_event_after_upload`, the vendored
        // matrix-sdk 0.18.0 crate's src/send_queue/upload.rs) and announces
        // it via `ReplacedLocalEvent` BEFORE the final `SentEvent` — captured
        // here so it can be handed back alongside the event id.
        let mut latest_content: Option<serde_json::Value> = None;
        loop {
            let remaining = budget.remaining(tokio::time::Instant::now());
            if remaining.is_zero() {
                return Ok(MediaSendOutcome::Queued(txn_id.to_string()));
            }
            match tokio::time::timeout(remaining, updates.recv()).await {
                Ok(Ok(RoomSendQueueUpdate::ReplacedLocalEvent { transaction_id, new_content }))
                    if transaction_id == txn_id =>
                {
                    let (raw, _event_type) = new_content.raw();
                    if let Ok(v) = raw.deserialize_as::<serde_json::Value>() {
                        latest_content = Some(v);
                    }
                    continue;
                }
                Ok(Ok(RoomSendQueueUpdate::SentEvent { transaction_id, event_id }))
                    if transaction_id == txn_id =>
                {
                    return Ok(MediaSendOutcome::Sent(event_id.to_string(), latest_content));
                }
                Ok(Ok(RoomSendQueueUpdate::SendError { transaction_id, error, is_recoverable }))
                    if transaction_id == txn_id =>
                {
                    if is_recoverable {
                        return Ok(MediaSendOutcome::Queued(txn_id.to_string()));
                    }
                    return Err(error.to_string());
                }
                Ok(Ok(_)) => continue,
                Ok(Err(_)) => return Ok(MediaSendOutcome::Queued(txn_id.to_string())),
                Err(_) => return Ok(MediaSendOutcome::Queued(txn_id.to_string())),
            }
        }
}

pub(crate) fn media_outcome_json(o: MediaSendOutcome) -> String {
    match o {
        MediaSendOutcome::Sent(event_id, content) => {
            let mut obj = serde_json::json!({"event_id": event_id});
            if let Some(c) = content {
                obj["content"] = c;
            }
            obj.to_string()
        }
        MediaSendOutcome::Queued(txn_id) => serde_json::json!({
            "queued": true,
            "local_id": txn_id,
        }).to_string(),
    }
}

/// Outcome of a durably-queued media/voice send, once the bounded wait in
/// `barechat_send_media` resolves (or times out). Distinct from
/// `SendOutcome` (barechat_send_message's own, text-only outcome type)
/// because a confirmed media send also carries the final event `content`
/// (real `url`/`file`/`info`) — see `barechat_send_media`'s own doc comment
/// on why that can't just be `SendOutcome::Sent`'s bare event id.
pub(crate) enum MediaSendOutcome {
    /// Confirmed sent — the real server event id, plus the final event
    /// content if it was observed via `ReplacedLocalEvent` before
    /// `SentEvent` arrived (it always should be, for any real attachment).
    Sent(String, Option<serde_json::Value>),
    /// Durably persisted to matrix-sdk's send-queue store, but not (yet)
    /// confirmed sent — same meaning as `SendOutcome::Queued`.
    Queued(String),
}
