// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;
use crate::outbox::HeldMediaSource;
use std::sync::atomic::{AtomicU8, Ordering};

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
/// `org.matrix.msc3245.voice` marker matches what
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
    // The core's own copy of what it needs to keep if the send fails before the queue.
    let hold = MediaHold::first(bc.db_path.as_deref(), bc.store_key.as_ref(), HeldMediaSource {
        room_id: room.room_id().to_string(),
        fname: fname.clone(),
        mime: mime_str.clone(),
        caption: caption_str.clone(),
        reply_event_id: reply_id_str.clone(),
        info_json: info_str.clone(),
        thumb_mime: thumb_mime_str.clone(),
        data: data_vec.clone(),
        thumb: thumb_vec.clone(),
    });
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
        // M8: unusable arguments are kept like any other failure before the queue.
        Err(e) => return match hold_media_failure(hold.as_ref(), e) {
            Ok(o) => to_c_string(&media_outcome_json(o)),
            Err(e) => err_json(&e),
        },
    };
    match bc.rt.block_on(run_media_send_held(&bc.account, room, args, MEDIA_SEND_WAIT, Duration::ZERO, hold.as_ref())) {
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
    let fname = ffi_core::cstr_arg!(bc, filename).to_owned();
    let mime_str = ffi_core::cstr_arg!(bc, mime_type).to_owned();
    let caption_str = ffi_core::cstr_arg!(bc, caption).to_owned();
    let reply_id_str = ffi_core::cstr_arg!(bc, reply_event_id).to_owned();
    let info_str = ffi_core::cstr_arg!(bc, info_json).to_owned();
    let thumb_mime_str = ffi_core::cstr_arg!(bc, thumb_mime).to_owned();
    let hold = MediaHold::first(bc.db_path.as_deref(), bc.store_key.as_ref(), HeldMediaSource {
        room_id: room.room_id().to_string(),
        fname: fname.clone(),
        mime: mime_str.clone(),
        caption: caption_str.clone(),
        reply_event_id: reply_id_str.clone(),
        info_json: info_str.clone(),
        thumb_mime: thumb_mime_str.clone(),
        data: data_vec.clone(),
        thumb: thumb_vec.clone(),
    });
    let args = match prepare_media_send(
        fname, mime_str, caption_str, reply_id_str, info_str, thumb_mime_str, data_vec, thumb_vec,
    ) {
        Ok(a) => a,
        // M8: unusable arguments are kept like any other failure before the queue.
        Err(e) => {
            return spawn_async_job(bc, &op_name, async move {
                hold_media_failure(hold.as_ref(), e).map(media_outcome_json)
            });
        }
    };
    let (wait, pause) = media_send_limits(&op_name);
    let account = bc.account.clone();
    spawn_async_job(bc, &op_name, async move {
        run_media_send_held(&account, room, args, wait, pause, hold.as_ref()).await.map(media_outcome_json)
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
    /// Set for a video note (`info.video_note` on an `m.video`): the SDK's
    /// typed content cannot carry the `org.barechat.video_note` key, so this
    /// send uploads first and queues the raw event content instead.
    pub(crate) note: Option<VideoNoteSpec>,
    /// Caller-chosen name (`info_json.send_token`) under which this send can be
    /// cancelled by `barechat_cancel_send` before the caller has been told its
    /// queue transaction id (see [`InflightSends`]). None: not cancellable that way.
    pub(crate) send_token: Option<String>,
}

/// What a video-note send needs besides the file itself.
pub(crate) struct VideoNoteSpec {
    pub(crate) dims: Option<(u32, u32)>,
    pub(crate) duration_ms: Option<u64>,
    pub(crate) caption: String,
    pub(crate) reply_event_id: String,
    pub(crate) thumb: Option<(Vec<u8>, String)>,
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
        video_note: bool,
        send_token: Option<String>,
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

    let note = if info.video_note && mime.type_() == mime::VIDEO {
        Some(VideoNoteSpec {
            dims: info.width.zip(info.height),
            duration_ms: info.duration_ms,
            caption: caption_str.clone(),
            reply_event_id: reply_id_str.clone(),
            thumb: thumb_vec.clone().map(|b| (b, thumb_mime_str.clone())),
        })
    } else { None };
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
    let send_token = info.send_token.filter(|t| !t.is_empty());
    Ok(MediaSendArgs { fname, mime, data: data_vec, config, note, send_token })
}

/// Idle bound of the wait for a media send to be confirmed: how long the send
/// may stand without any progress before it is answered as queued. Not a limit
/// on the whole send.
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

/// The media wait bound: an IDLE bound, not a total one. It starts once the
/// setup (the recipient-device guard and anything else waiting on the network
/// before the queue takes the request) has ended: setup is not idle time of the
/// send. Every sign of progress of the send ([MediaWaitBudget::touch]) restarts it. A send is given
/// up as queued only after `idle` passed with no progress, so a large upload
/// that keeps moving is never cut off by its size alone. Time is passed in, so
/// the rules are testable without a clock.
#[derive(Clone, Copy)]
pub(crate) struct MediaWaitBudget { idle: Duration, deadline: tokio::time::Instant }
impl MediaWaitBudget {
    fn start_now(idle: Duration) -> Self { let now = tokio::time::Instant::now(); Self { idle, deadline: now + idle } }
    /// Injected clock, for the tests of the rules only: production code gets a
    /// budget only through [media_wait_begin], after its setup.
    #[cfg(test)]
    pub(crate) fn start(now: tokio::time::Instant, idle: Duration) -> Self { Self { idle, deadline: now + idle } }
    pub(crate) fn remaining(&self, now: tokio::time::Instant) -> Duration { self.deadline.saturating_duration_since(now) }
    /// Progress was seen at `now`: the idle period starts over.
    pub(crate) fn touch(&mut self, now: tokio::time::Instant) { self.deadline = now + self.idle; }
    /// How long the send has been without progress at `now` (capped at the bound).
    pub(crate) fn idle_for(&self, now: tokio::time::Instant) -> Duration { self.idle - self.remaining(now) }
}

/// The only way to get a wait budget: runs the setup (`setup_pause` is the
/// test-injected part of it, then the caller's `setup`, e.g. the recipient
/// guard), THEN starts the idle bound. Returns the setup's result, the budget
/// and how long the setup took. The guard keeps its own bounds; none of its
/// time is taken from the send's idle bound.
pub(crate) async fn media_wait_begin<T>(
    wait: Duration, setup_pause: Duration, setup: impl std::future::Future<Output = T>,
) -> (T, MediaWaitBudget, Duration) {
    let began = tokio::time::Instant::now();
    if !setup_pause.is_zero() { tokio::time::sleep(setup_pause).await; }
    let out = setup.await;
    let took = began.elapsed();
    (out, MediaWaitBudget::start_now(wait), took)
}

/// The durable send-queue upload plus bounded (20 s) wait, as an async fn so
/// the blocking call can `block_on` it and the `_start` twin can spawn it.
pub(crate) async fn run_media_send(state: Arc<AccountState>, room: Room, args: MediaSendArgs, wait: Duration, setup_pause: Duration) -> Result<MediaSendOutcome, String> {
    run_media_send_held(&state, room, args, wait, setup_pause, None).await
}

/// What the core keeps of a media send, and where. `first`: the first attempt,
/// which keeps nothing unless it fails before the queue takes the request;
/// `existing`: the retry of a send already held (same row, same transaction id).
pub(crate) struct MediaHold {
    db: String,
    key: Option<[u8; 32]>,
    /// Set for a first attempt: what to store if it fails before the queue.
    source: Option<Arc<HeldMediaSource>>,
    /// Set for a first attempt: its entry among the sends the queue does not
    /// hold yet, through which it can be kept from outside.
    ticket: Option<Ticket>,
    /// Set for a retry: the transaction id of the held row, also the id the queue gets.
    txn: Option<ruma_common::OwnedTransactionId>,
}

impl MediaHold {
    /// None when the account has no store directory (nothing can be kept then).
    pub(crate) fn first(db: Option<&str>, key: Option<&[u8; 32]>, source: HeldMediaSource) -> Option<Self> {
        let (db, key, source) = (db?.to_owned(), key.copied(), Arc::new(source));
        let ticket = Some(Ticket::register(&db, key, source.clone()));
        Some(Self { db, key, source: Some(source), ticket, txn: None })
    }
    pub(crate) fn existing(db: &str, key: Option<&[u8; 32]>, txn: &str) -> Self {
        Self { db: db.to_owned(), key: key.copied(), source: None, ticket: None, txn: Some(txn.to_owned().into()) }
    }
}

/// A media send that failed before the send queue took it: held by the core
/// under a transaction id (listed pending, retried or discarded by that id),
/// answered as [MediaSendOutcome::Failed]. For a retry the row already exists
/// and just stays. Without a hold, or when keeping it fails, the original
/// error is returned as before.
pub(crate) fn hold_media_failure(hold: Option<&MediaHold>, e: String) -> Result<MediaSendOutcome, String> {
    let Some(h) = hold else { return Err(e) };
    if let Some(txn) = &h.txn { return Ok(MediaSendOutcome::Failed(txn.to_string(), e)); }
    let Some(src) = &h.source else { return Err(e) };
    let stored = match &h.ticket {
        // Already kept from outside, under this id.
        Some(t) if t.held() => Ok(t.txn.to_string()),
        Some(t) => crate::outbox::held_media_store_as(&h.db, h.key.as_ref(), src, t.txn.as_str()),
        None => crate::outbox::held_media_store(&h.db, h.key.as_ref(), src),
    };
    match stored {
        Ok(txn) => Ok(MediaSendOutcome::Failed(txn, e)),
        Err(_) => Err(e),
    }
}

/// [run_media_send] with the hold: a failure before the queue takes the
/// request becomes a held send ([hold_media_failure]); anything from the moment
/// the queue holds the request on is not held (the queue or the server has
/// the event). For a retry the row and its bytes are dropped as soon as the
/// queue holds the request or the send ended.
pub(crate) async fn run_media_send_held(state: &AccountState, room: Room, args: MediaSendArgs, wait: Duration, setup_pause: Duration, hold: Option<&MediaHold>) -> Result<MediaSendOutcome, String> {
    let res = run_media_send_noted(state, room, args, wait, setup_pause, hold).await;
    if let Some(h) = hold
        && let Some(t) = &h.ticket
    {
        crate::media_reconcile::unmark(&h.db, t.txn.as_str());
    }
    res
}

async fn run_media_send_noted(state: &AccountState, room: Room, args: MediaSendArgs, wait: Duration, setup_pause: Duration, hold: Option<&MediaHold>) -> Result<MediaSendOutcome, String> {
    // Noted until the send ends: a client closed in the middle leaves the note,
    // and the next opening of the store finishes the story.
    let noted = hold.and_then(|h| Some((h, h.ticket.as_ref()?, h.source.as_ref()?)));
    if let Some((h, t, src)) = noted {
        crate::media_reconcile::mark(&h.db, h.key.as_ref(), t.txn.as_str(), src);
    }
    let mut queued = false;
    let res = run_media_send_inner(state, room, args, wait, setup_pause, hold.and_then(|h| h.txn.clone()), hold.and_then(|h| h.ticket.as_ref()), &mut queued).await;
    match res {
        Err(e) if !queued => hold_media_failure(hold, e),
        other => {
            if let Some(h) = hold.filter(|h| h.txn.is_some()) {
                if let Some(t) = &h.txn { let _ = crate::outbox::outbox_delete(&h.db, t.as_str()); }
            }
            other
        }
    }
}

/// The send itself. `retry_txn`: the transaction id the queue must use (a
/// retry of a held send). `queued` is set once the queue holds the request.
// The media send's one enqueue (video note raw content; every other media kind goes
// through the SDK's send_attachment, which takes the same one txn id): see clippy.toml.
// The allow is on that enqueue call alone, not on this function: a fallback to the
// unnamed `send_raw` (what a vendor bump without `send_raw_with_txn` compiles to)
// must fail check_core_lints, not pass it and leave the wait watching an id no
// request was stored under.
async fn run_media_send_inner(state: &AccountState, room: Room, args: MediaSendArgs, wait: Duration, setup_pause: Duration, retry_txn: Option<ruma_common::OwnedTransactionId>, ticket: Option<&Ticket>, queued: &mut bool) -> Result<MediaSendOutcome, String> {
    let MediaSendArgs { fname, mime, data: data_vec, config, note, send_token } = args;
    let room_id = room.room_id().to_string();
    let _inflight = send_token.as_ref().map(|t| InflightGuard::register(t, &room_id));
        // REQ-E2EE-016: same "make sure device lists are fresh before
        // queueing" fix barechat_send_message already applies — now via the
        // local-only encryption_state() check (see ensure_recipient_devices_
        // fresh's own doc comment for the regression this fixed).
        // REQ-E2EE-021/024/025: the same guards as the text send, before
        // anything is uploaded or queued; counts inside the 20 s budget.
        //
        // The guard may wait on the network (device refresh: up to 5 s + 15 s with
        // the server unreachable) before the queue holds anything, and the pending
        // list is the queue's echoes. A first attempt therefore takes its queue
        // transaction id up front and is listed as pending for that id from here
        // until the queue holds the request under the same id.
        // The id is chosen here, never learned from the room's update channel
        // (see the TEXT_SEND_OWN_TXN anchor in timeline.rs).
        let first = retry_txn.is_none();
        let txn_id = retry_txn
            .or_else(|| ticket.map(|t| t.txn.clone()))
            .unwrap_or_else(|| ruma_common::TransactionId::new().to_owned());
        let preparing = first.then(|| PreparingMedia::register(&room_id, &fname, txn_id.clone()));
        // The idle bound of the wait starts only after the guard: its device
        // refresh (own bounds) is setup, not a send standing still.
        let (pre_send, mut budget, setup_took) = media_wait_begin(wait, setup_pause, pre_send_guard(state, &room)).await;
        let pre_send = pre_send?;
        if inflight_cancelled(send_token.as_deref()) { return Ok(MediaSendOutcome::Cancelled); }
        // The SDK disables the whole send queue on a recoverable send error (a
        // transient /keys/claim or network timeout) and its sending task then
        // sleeps, so the event stays queued with no progress and the idle wait
        // below answers Queued once MEDIA_SEND_WAIT passes even though the upload
        // already finished. Wake a stopped queue and refresh its e2ee session
        // through the one legal entry — the same enable+resume the outbox/held
        // and console retries use (outbox held-media run); a running queue is
        // only re-asserted. clippy forbids set_enabled anywhere but e2ee_guard.
        // START_MEDIA_SEND_OFFLINE_EARLY_EXIT
        // purpose: While the network is known to be down, skip the queue wake:
        //   the resume on the next successful sync round does it, and its
        //   device refresh would only hold this caller for the whole budget.
        // input: this account's measured network state.
        // output: none.
        // sideEffects: none when down; otherwise wakes the send queue.
        // END_MEDIA_SEND_OFFLINE_EARLY_EXIT
        if !state.network.down() {
            crate::timeline::wake_send_queue_for_enqueue(state, &room).await;
        }
        // Upload progress is what keeps the idle bound of the wait alive.
        room.client().send_queue().enable_upload_progress(true);
        let queue = room.send_queue();
        let (_, mut updates) = queue.subscribe().await.map_err(|e| e.to_string())?;
        let mut note_content: Option<serde_json::Value> = None;
        let _send_handle = if let Some(spec) = note {
            // Video note: upload (encrypted in an encrypted room), then queue the
            // raw m.video content carrying `org.barechat.video_note`.
            let client = room.client();
            let size = data_vec.len() as u64;
            let up = crate::media::upload_bytes_for_room(&client, &room, data_vec, mime.to_string(), fname.clone()).await?;
            let up: serde_json::Value = serde_json::from_str(&up).map_err(|e| e.to_string())?;
            let (_, mut content) = crate::console_media::raw_media_content(
                crate::console_media::ConsoleMediaKind::VideoNote, &fname, &spec.caption, &up,
                mime.as_ref(), size, spec.dims, spec.duration_ms)?;
            if let Some((tb, tm)) = spec.thumb {
                let tm = if tm.is_empty() { "image/jpeg".to_string() } else { tm };
                let tsize = tb.len() as u64;
                let t = crate::media::upload_bytes_for_room(&client, &room, tb, tm.clone(), String::new()).await?;
                let t: serde_json::Value = serde_json::from_str(&t).map_err(|e| e.to_string())?;
                if let Some(u) = t.get("url") { content["info"]["thumbnail_url"] = u.clone(); }
                if let Some(f) = t.get("file") { content["info"]["thumbnail_file"] = f.clone(); }
                content["info"]["thumbnail_info"] = serde_json::json!({"mimetype": tm, "size": tsize});
            }
            if !spec.reply_event_id.is_empty() {
                content["m.relates_to"] = serde_json::json!({"m.in_reply_to": {"event_id": spec.reply_event_id}});
            }
            let raw = ruma::serde::Raw::from_json(
                serde_json::value::to_raw_value(&content).map_err(|e| e.to_string())?);
            // Cancelled during the uploads: nothing was queued, so nothing is sent.
            if inflight_cancelled(send_token.as_deref()) { return Ok(MediaSendOutcome::Cancelled); }
            note_content = Some(content);
            if ticket.is_some_and(|t| !t.claim_for_queue()) {
                return Ok(MediaSendOutcome::Failed(txn_id.to_string(), KEPT_UNSENT.to_string()));
            }
            #[allow(clippy::disallowed_methods)]
            let handle = queue.send_raw_with_txn(raw, "m.room.message".to_string(), Some(txn_id.clone())).await.map_err(|e| e.to_string())?;
            handle
        } else {
            if inflight_cancelled(send_token.as_deref()) { return Ok(MediaSendOutcome::Cancelled); }
            if ticket.is_some_and(|t| !t.claim_for_queue()) {
                return Ok(MediaSendOutcome::Failed(txn_id.to_string(), KEPT_UNSENT.to_string()));
            }
            let config = config.txn_id(txn_id.clone());
            queue
                .send_attachment(fname, mime, data_vec, config)
                .await
                .map_err(|e| e.to_string())?
        };
        *queued = true;
        if ticket.is_some_and(Ticket::finish) {
            if let Err(e) = _send_handle.abort().await {
                tracing::warn!("kept send not taken back from the queue: {e}");
            }
            return Ok(MediaSendOutcome::Failed(txn_id.to_string(), KEPT_UNSENT.to_string()));
        }
        drop(preparing);
        // The queue has the request: the idle bound counts from here. The queue
        // wake and a video note upload above wait on the network before that and
        // are setup, not a send standing still.
        budget.touch(tokio::time::Instant::now());

        tracing::info!("send_trace: kind=media txn={} queued wake sent", txn_id);

        // Now the queue transaction is known: a cancel that arrived before this
        // point only set a flag, so apply it here; later cancels find the txn.
        if let Some(t) = send_token.as_deref() {
            if inflight_set_txn(t, txn_id.as_str()) {
                let client = room.client();
                if let Ok(rid) = RoomId::parse(&room_id) {
                    if let Ok(crate::outbox::AbortOutcome::Aborted) =
                        crate::outbox::abort_pending_send(&client, &rid, txn_id.as_str()).await
                    {
                        return Ok(MediaSendOutcome::Cancelled);
                    }
                }
            }
        }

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
        let confirmed = || queue.sent_event_id(&txn_id).map(|e| e.to_string());
        match wait_media_outcome(&mut updates, &txn_id, budget, note_content, &state.network, &confirmed).await {
            MediaWaitEnd::Sent(event_id, content) => {
                // REQ-E2EE-025/026: confirmed sent is not enough; the room
                // key must also have reached someone.
                post_send_check(&room, &pre_send).await?;
                Ok(MediaSendOutcome::Sent(event_id, content))
            }
            MediaWaitEnd::Cancelled => Ok(MediaSendOutcome::Cancelled),
            MediaWaitEnd::Failed(e) => Ok(MediaSendOutcome::Failed(txn_id.to_string(), e)),
            MediaWaitEnd::Queued(idle) => Ok(MediaSendOutcome::Queued(txn_id.to_string(), idle, setup_took)),
        }
}

/// Why a send kept from outside did not go to the queue.
const KEPT_UNSENT: &str = "kept unsent: the account was left";

const PREPARING: u8 = 0;
/// The queue is writing the file to the store: not safe yet.
const QUEUING: u8 = 1;
const HELD: u8 = 2;

/// A media send the queue does not hold yet: until it does, closing the client
/// would lose the file, so it can be written out as a held send instead.
struct Unqueued {
    db: String,
    key: Option<[u8; 32]>,
    txn: ruma_common::OwnedTransactionId,
    src: Arc<HeldMediaSource>,
    state: Arc<AtomicU8>,
}

static UNQUEUED: std::sync::Mutex<Vec<Unqueued>> = std::sync::Mutex::new(Vec::new());
/// Signalled when a send leaves [UNQUEUED].
static UNQUEUED_LEFT: std::sync::Condvar = std::sync::Condvar::new();

/// The send's own side of its [Unqueued] entry.
pub(crate) struct Ticket {
    txn: ruma_common::OwnedTransactionId,
    state: Arc<AtomicU8>,
}

impl Ticket {
    fn register(db: &str, key: Option<[u8; 32]>, src: Arc<HeldMediaSource>) -> Self {
        let txn = ruma_common::TransactionId::new().to_owned();
        let state = Arc::new(AtomicU8::new(PREPARING));
        UNQUEUED.lock().unwrap().push(Unqueued { db: db.to_owned(), key, txn: txn.clone(), src, state: state.clone() });
        Self { txn, state }
    }
    /// False when the send has been kept from outside: it must not be queued too.
    fn claim_for_queue(&self) -> bool {
        self.state.compare_exchange(PREPARING, QUEUING, Ordering::SeqCst, Ordering::SeqCst).is_ok()
    }
    fn held(&self) -> bool {
        self.state.load(Ordering::SeqCst) == HELD
    }
    /// Takes the entry off; true when a held copy had been written meanwhile.
    fn finish(&self) -> bool {
        self.forget();
        self.held()
    }
    fn forget(&self) {
        UNQUEUED.lock().unwrap().retain(|e| e.txn != self.txn);
        UNQUEUED_LEFT.notify_all();
    }
}

impl Drop for Ticket {
    fn drop(&mut self) {
        self.forget();
    }
}

/// `txn` is a send of this process the queue does not hold yet.
pub(crate) fn is_unqueued(txn: &str) -> bool {
    UNQUEUED.lock().unwrap().iter().any(|e| e.txn.as_str() == txn)
}

/// Returns once the queue holds every media send of `db`, or after `limit`.
pub(crate) fn wait_queued(db: &str, limit: Duration) {
    let entries = UNQUEUED.lock().unwrap();
    let _ = UNQUEUED_LEFT.wait_timeout_while(entries, limit, |e| {
        e.iter().any(|e| e.db == db && e.state.load(Ordering::SeqCst) != HELD)
    });
}

/// Writes out every media send of `db` still before the queue as a held send:
/// it stays listed in its chat, unsent, to be retried or discarded. Returns how
/// many were kept.
pub(crate) fn hold_unqueued(db: &str) -> usize {
    let entries = UNQUEUED.lock().unwrap();
    let mut kept = 0;
    for e in entries.iter().filter(|e| e.db == db) {
        let before = e.state.swap(HELD, Ordering::SeqCst);
        if before == HELD {
            continue;
        }
        match crate::outbox::held_media_store_as(&e.db, e.key.as_ref(), &e.src, e.txn.as_str()) {
            Ok(_) => kept += 1,
            Err(err) => {
                e.state.store(before, Ordering::SeqCst);
                tracing::warn!("media send not kept: {err}");
            }
        }
    }
    kept
}

/// Before the store is closed: waits up to `wait_ms` for the media sends to
/// reach the queue, then keeps the rest. Returns how many were kept. Blocks.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_hold_unqueued_media(handle: *mut BareChatClient, wait_ms: i32) -> i32 {
    let bc = handle_ref!(handle, -1);
    bc.db_path.as_deref().map_or(0, |db| {
        wait_queued(db, Duration::from_millis(wait_ms.max(0) as u64));
        hold_unqueued(db) as i32
    })
}

/// Keeps a file the person sent that never reached a send: listed unsent in
/// its chat, to be retried or discarded. 0 when kept.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_hold_media(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    data: *const u8,
    len: i32,
    mime_type: *const c_char,
    filename: *const c_char,
    caption: *const c_char,
) -> i32 {
    let bc = handle_ref!(handle, -1);
    let bytes = if data.is_null() { Vec::new() }
        else { unsafe { std::slice::from_raw_parts(data, len.max(0) as usize) }.to_vec() };
    let src = HeldMediaSource {
        room_id: ffi_core::cstr_arg!(bc, room_id).to_owned(),
        fname: ffi_core::cstr_arg!(bc, filename).to_owned(),
        mime: ffi_core::cstr_arg!(bc, mime_type).to_owned(),
        caption: ffi_core::cstr_arg!(bc, caption).to_owned(),
        reply_event_id: String::new(),
        info_json: "{}".to_string(),
        thumb_mime: String::new(),
        data: bytes,
        thumb: None,
    };
    let Some(db) = bc.db_path.as_deref() else { return -1 };
    match crate::outbox::held_media_store(db, bc.store_key.as_ref(), &src) {
        Ok(_) => 0,
        Err(e) => { set_err(bc, e); -1 }
    }
}

/// How the wait for one media send ended.
pub(crate) enum MediaWaitEnd {
    Sent(String, Option<serde_json::Value>),
    Cancelled,
    /// Wedged for good (error text).
    Failed(String),
    /// Not confirmed: no progress for this long (the idle bound, or less when
    /// the queue itself said the send is parked on a recoverable error).
    Queued(Duration),
}

/// The queue's own record of a confirmed send: the event id, if the server has
/// taken the request. The waits read it before they give a send up, because an
/// update can be lost (a lagged channel) while the state cannot.
pub(crate) type Confirmed<'a> = &'a (dyn Fn() -> Option<String> + Send + Sync);

/// The one wait for the outcome of a queued media send, used by the app and the
/// console alike: until the send is confirmed, cancelled or wedged, as long as
/// it makes progress. The idle bound restarts on every sign of progress of THIS
/// send (upload bytes moved, upload finished, local echo replaced, a retry
/// begun), so only a send that stands still for the whole bound is answered
/// as queued. Other sends' updates are not progress.
pub(crate) async fn wait_media_outcome(
    updates: &mut tokio::sync::broadcast::Receiver<RoomSendQueueUpdate>,
    txn_id: &ruma_common::OwnedTransactionId,
    mut budget: MediaWaitBudget,
    mut latest_content: Option<serde_json::Value>,
    network: &NetworkSignal,
    confirmed: Confirmed<'_>,
) -> MediaWaitEnd {
    use tokio::sync::broadcast::error::RecvError;
    // Not confirmed by any update: sent after all if the queue says so.
    let unheard = |content: &mut Option<serde_json::Value>, idle: Duration| match confirmed() {
        Some(event_id) => MediaWaitEnd::Sent(event_id, content.take()),
        None => MediaWaitEnd::Queued(idle),
    };
    let mut last_progress: Option<(usize, usize)> = None;
    loop {
        let now = tokio::time::Instant::now();
        // START_MEDIA_WAIT_OFFLINE_EXIT
        // purpose: The early answer shared with the text wait: while the
        //   network is known to be down, the send is durably queued and no
        //   progress can come, so answer Queued now with the idle time spent.
        // input: the account's measured network state.
        // output: none; the wait returns Queued when down.
        // sideEffects: none.
        // END_MEDIA_WAIT_OFFLINE_EXIT
        if network.down() { return unheard(&mut latest_content, budget.idle_for(now)); }
        let remaining = budget.remaining(now);
        // At zero the bound is spent, but what the queue already delivered is
        // still read once (a SentEvent waiting there is Sent, not Queued).
        let next = if remaining.is_zero() {
            use tokio::sync::broadcast::error::TryRecvError;
            match updates.try_recv() {
                Ok(u) => Ok(Ok(u)),
                Err(TryRecvError::Empty) => return unheard(&mut latest_content, budget.idle_for(now)),
                Err(TryRecvError::Closed) => Ok(Err(RecvError::Closed)),
                Err(TryRecvError::Lagged(n)) => Ok(Err(RecvError::Lagged(n))),
            }
        } else {
            tokio::time::timeout(remaining, updates.recv()).await.map_err(|_| ())
        };
        match next {
            Ok(Ok(RoomSendQueueUpdate::ReplacedLocalEvent { transaction_id, new_content }))
                if &transaction_id == txn_id =>
            {
                let (raw, _event_type) = new_content.raw();
                if let Ok(v) = raw.deserialize_as::<serde_json::Value>() {
                    latest_content = Some(v);
                }
                budget.touch(tokio::time::Instant::now());
            }
            Ok(Ok(RoomSendQueueUpdate::MediaUpload { related_to, file, progress, .. }))
                if &related_to == txn_id =>
            {
                let p = (progress.current, progress.total);
                if file.is_some() || last_progress != Some(p) {
                    last_progress = Some(p);
                    budget.touch(tokio::time::Instant::now());
                }
            }
            Ok(Ok(RoomSendQueueUpdate::RetryEvent { transaction_id })) if &transaction_id == txn_id => {
                budget.touch(tokio::time::Instant::now());
            }
            Ok(Ok(RoomSendQueueUpdate::CancelledLocalEvent { transaction_id })) if &transaction_id == txn_id => {
                return MediaWaitEnd::Cancelled;
            }
            Ok(Ok(RoomSendQueueUpdate::SentEvent { transaction_id, event_id })) if &transaction_id == txn_id => {
                return MediaWaitEnd::Sent(event_id.to_string(), latest_content);
            }
            Ok(Ok(RoomSendQueueUpdate::SendError { transaction_id, error, is_recoverable }))
                if &transaction_id == txn_id =>
            {
                if is_recoverable {
                    // The queue parked the send itself: nothing more will move.
                    return unheard(&mut latest_content, budget.idle_for(tokio::time::Instant::now()));
                }
                // Wedged, but still in the queue under this transaction.
                return MediaWaitEnd::Failed(error.to_string());
            }
            Ok(Ok(_)) => {}
            // Missed updates: the send may have moved; the idle bound still ends the wait.
            Ok(Err(RecvError::Lagged(_))) => {
                if let Some(event_id) = confirmed() { return MediaWaitEnd::Sent(event_id, latest_content); }
                budget.touch(tokio::time::Instant::now());
            }
            Ok(Err(RecvError::Closed)) => return unheard(&mut latest_content, budget.idle_for(tokio::time::Instant::now())),
            Err(_) => return unheard(&mut latest_content, budget.idle_for(tokio::time::Instant::now())),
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
        MediaSendOutcome::Failed(txn_id, e) => serde_json::json!({"failed": true, "local_id": txn_id, "reason": e}).to_string(),
        MediaSendOutcome::Cancelled => serde_json::json!({"cancelled": true}).to_string(),
        MediaSendOutcome::Queued(txn_id, _, _) => serde_json::json!({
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
    /// The duration is the setup (recipient guard) time, kept out of the idle bound.
    Queued(String, Duration, Duration),
    /// The send failed for good but its request stays in the send queue as a
    /// wedged one (transaction id, error text): listed by
    /// `barechat_get_pending_sends`, resent by `barechat_retry_pending_send`.
    Failed(String, String),
    /// The caller cancelled the send (`barechat_cancel_send`) before it went
    /// out: the queue request is gone and nothing reached the room.
    Cancelled,
}

/// Sends the caller can still cancel by their own token, i.e. whose
/// `run_media_send` has not returned yet. The caller (Dart) does not learn the
/// queue transaction id until that call returns (up to 20 s, or until the
/// upload ends), so without this a cancel during the upload had nothing to
/// name. Entry: room id, the queue txn once known, and a cancel flag a cancel
/// leaves when the txn is not known yet (the send applies it itself as soon as
/// it has the txn, or before it queues anything).
static INFLIGHT_SENDS: std::sync::Mutex<Vec<InflightSend>> = std::sync::Mutex::new(Vec::new());

struct InflightSend { token: String, room_id: String, txn: Option<String>, cancelled: bool }

/// A first media send that has not reached the queue yet (the send guard is
/// still running). Listed by `pending_sends_json` under the transaction id the
/// queue is given later, so the bubble exists from the moment the user sends.
static PREPARING_MEDIA: std::sync::Mutex<Vec<(String, String, String, u64)>> = std::sync::Mutex::new(Vec::new());

pub(crate) struct PreparingMedia { pub(crate) txn: ruma_common::OwnedTransactionId }

impl PreparingMedia {
    fn register(room_id: &str, fname: &str, txn: ruma_common::OwnedTransactionId) -> Self {
        let ms = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0);
        PREPARING_MEDIA.lock().unwrap().push((room_id.to_owned(), txn.to_string(), fname.to_owned(), ms));
        Self { txn }
    }
}

impl Drop for PreparingMedia {
    fn drop(&mut self) {
        PREPARING_MEDIA.lock().unwrap().retain(|e| e.1 != self.txn.as_str());
    }
}

/// (transaction id, file name, created ms) of `room_id`'s media sends still before the queue.
pub(crate) fn preparing_media(room_id: &str) -> Vec<(String, String, u64)> {
    PREPARING_MEDIA.lock().unwrap().iter().filter(|e| e.0 == room_id).map(|e| (e.1.clone(), e.2.clone(), e.3)).collect()
}

/// Registration of one running send; removes it when the send ends, however it ends.
pub(crate) struct InflightGuard(String);

impl InflightGuard {
    pub(crate) fn register(token: &str, room_id: &str) -> Self {
        let mut v = INFLIGHT_SENDS.lock().unwrap();
        v.retain(|e| e.token != token);
        v.push(InflightSend { token: token.to_owned(), room_id: room_id.to_owned(), txn: None, cancelled: false });
        InflightGuard(token.to_owned())
    }
}

impl Drop for InflightGuard {
    fn drop(&mut self) {
        INFLIGHT_SENDS.lock().unwrap().retain(|e| e.token != self.0);
    }
}

/// True when a cancel already arrived for this still-unqueued send.
pub(crate) fn inflight_cancelled(token: Option<&str>) -> bool {
    let Some(t) = token else { return false };
    INFLIGHT_SENDS.lock().unwrap().iter().any(|e| e.token == t && e.cancelled)
}

/// Records the queue txn of a running send; true when a cancel is pending for it.
pub(crate) fn inflight_set_txn(token: &str, txn: &str) -> bool {
    let mut v = INFLIGHT_SENDS.lock().unwrap();
    match v.iter_mut().find(|e| e.token == token) {
        Some(e) => { e.txn = Some(txn.to_owned()); e.cancelled }
        None => false,
    }
}

/// What `cancel_send` found out, as the wire JSON `barechat_cancel_send` returns.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct CancelOutcome { pub(crate) cancelled: bool, pub(crate) reason: &'static str }

impl CancelOutcome {
    pub(crate) fn to_json(&self) -> String {
        serde_json::json!({"ok": true, "cancelled": self.cancelled, "reason": self.reason}).to_string()
    }
}

/// Cancels the own send named by `local_id`: either the token a running
/// `run_media_send` was started with, or a queue transaction id (the
/// `local_id` a queued send reported). Nothing that was cancelled reaches the
/// room, now or after a restart (the queue request is removed from the
/// persisted queue). `cancelled: false` means it could not be taken back:
/// `already_sent` (the request had gone out) or `not_found` (the queue holds
/// no such request, typically because it was confirmed and dropped).
pub(crate) async fn cancel_send(
    client: &Client,
    db_path: Option<&str>,
    room_id: &RoomId,
    local_id: &str,
) -> Result<CancelOutcome, String> {
    let txn: String = {
        let mut v = INFLIGHT_SENDS.lock().unwrap();
        match v.iter_mut().find(|e| e.token == local_id && e.room_id == room_id.as_str()) {
            Some(e) => match &e.txn {
                Some(t) => t.clone(),
                None => {
                    e.cancelled = true;
                    return Ok(CancelOutcome { cancelled: true, reason: "before_queue" });
                }
            },
            None => local_id.to_owned(),
        }
    };
    use crate::outbox::AbortOutcome;
    Ok(match crate::outbox::abort_pending_send_and_forget(client, db_path, room_id, &txn).await? {
        AbortOutcome::Aborted => CancelOutcome { cancelled: true, reason: "aborted" },
        AbortOutcome::AlreadySent | AbortOutcome::InFlight => CancelOutcome { cancelled: false, reason: "already_sent" },
        AbortOutcome::NotFound => CancelOutcome { cancelled: false, reason: "not_found" },
    })
}

/// Cancels an own send that is still uploading or queued, by `local_id` (see
/// [`cancel_send`]). Answer `{"ok":true,"cancelled":true|false,"reason":...}`
/// or `{"error":...}`. Waits on the send queue's lock inside the call, so the
/// Dart side runs it off the UI isolate.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_cancel_send(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    local_id: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let room_str = ffi_core::cstr_arg!(bc, room_id);
    let local = ffi_core::cstr_arg!(bc, local_id);
    let Ok(rid) = RoomId::parse(room_str) else { return err_json("invalid room_id") };
    let Some(client) = bc.client.clone() else { return err_json("not logged in") };
    let db = bc.db_path.clone();
    match bc.rt.block_on(cancel_send(&client, db.as_deref(), &rid, local)) {
        Ok(o) => to_c_string(&o.to_json()),
        Err(e) => { set_err(bc, &e); err_json(&e) }
    }
}

#[cfg(test)]
mod keep_wait_tests {
    use super::*;

    #[test]
    fn the_wait_ends_when_the_send_has_left() {
        let src = Arc::new(HeldMediaSource {
            room_id: "!r:x".into(), fname: "f".into(), mime: "text/plain".into(), caption: String::new(),
            reply_event_id: String::new(), info_json: "{}".into(), thumb_mime: String::new(), data: vec![1], thumb: None,
        });
        let ticket = Ticket::register("wait-test", None, src);
        let at = std::time::Instant::now();
        wait_queued("wait-test", Duration::from_millis(100));
        assert!(at.elapsed() >= Duration::from_millis(100), "it is still on its way");
        let leaves = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(100));
            drop(ticket);
        });
        let at = std::time::Instant::now();
        wait_queued("wait-test", Duration::from_secs(20));
        assert!(at.elapsed() < Duration::from_secs(10), "woken, not timed out");
        leaves.join().unwrap();
    }
}
