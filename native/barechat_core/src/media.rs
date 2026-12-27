// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// ──────────────── upload media ────────────────

#[unsafe(no_mangle)]
pub extern "C" fn barechat_upload_media(
    handle: *mut BareChatClient,
    data: *const u8,
    len: i32,
    mime_type: *const c_char,
    filename: *const c_char,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    // REQ-ROOM-046: the job slot is named by the caller, one per call.
    let op = ffi_core::cstr_arg!(bc, op).to_owned();
    let mime_str = ffi_core::cstr_arg!(bc, mime_type).to_owned();
    let fname = if filename.is_null() { String::new() } else { ffi_core::cstr_arg!(bc, filename).to_owned() };
    let Some(data_vec) = unsafe { ffi_bytes(data, len) }.map(<[u8]>::to_vec) else { return -1 };
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return -1 };

    spawn_async_job(bc, &op, async move {
        let mut req = create_content::v3::Request::new(data_vec);
        req.content_type = Some(mime_str);
        if !fname.is_empty() { req.filename = Some(fname); }
        let response = client.send(req).await.map_err(|e| e.to_string())?;
        Ok(serde_json::json!({"content_uri": response.content_uri.to_string()}).to_string())
    })
}

// ──────────────── encrypted media (attachments in E2EE rooms) ────────────────
//
// Pre-existing, app-wide gap fixed here: every media message (image, video,
// file, sticker, thumbnail) was uploaded/referenced via a plain `content.url`
// — even in an encrypted room, where matrix-sdk's room.send() only E2EE's the
// message *envelope*. The actual bytes sat in plaintext on the homeserver's
// media repo. This also breaks interop: a real client (Element etc.) in a
// shared encrypted room already sends `content.file`-shaped encrypted
// attachments, which BareChat couldn't render at all.
//
// Fix: mirror the spec's "Sending encrypted attachments"
// (https://spec.matrix.org/v1.11/client-server-api/#sending-encrypted-attachments)
// using matrix-sdk-crypto's own AES-CTR-256 primitives (AttachmentEncryptor /
// AttachmentDecryptor / MediaEncryptionInfo) rather than hand-rolling AES.
// room.latest_encryption_state() (already used for is_encrypted() in
// room_to_json/sync above) decides plain vs. encrypted per room; unencrypted
// rooms keep the exact byte-identical plain-url path (barechat_upload_media
// above is untouched, and the plain branch below matches it).

/// Cache directory for decrypted media (barechat_decrypt_media): lives under
/// the same sqlite-store directory barechat_init was given, so it survives
/// restarts and is cleaned up along with the rest of the session's on-disk
/// state. Falls back to the system temp dir for handles with no db_path
/// (mirrors make_client's own in-memory-session fallback).
pub(crate) fn media_cache_dir(bc: &BareChatClient) -> std::path::PathBuf {
    let dir = match &bc.db_path {
        Some(p) => Path::new(p).join("media_cache"),
        None => std::env::temp_dir().join("barechat_media_cache"),
    };
    let _ = std::fs::create_dir_all(&dir);
    dir
}

/// A cache filename safe on every target filesystem, unique per mxc URI. Mxc
/// ids are opaque, server-generated tokens rather than user-controlled
/// strings, but sanitize defensively regardless of that.
pub(crate) fn sanitize_cache_key(s: &str) -> String {
    s.chars().map(|c| if c.is_ascii_alphanumeric() { c } else { '_' }).collect()
}

/// Fetch raw media bytes for `mxc`, authenticated when the homeserver
/// supports it (Matrix 1.11 `authenticated_media`, MSC3916), falling back to
/// the pre-1.11 unauthenticated download endpoint otherwise. Mirrors
/// matrix-sdk's own negotiation in `Media::get_media_content`
/// (matrix-sdk-0.18.0/src/media.rs) rather than hardcoding one endpoint.
#[allow(deprecated)]
pub(crate) async fn fetch_media_bytes_with_type(
    client: &Client,
    mxc: &str,
) -> Result<(Vec<u8>, Option<String>), String> {
    let mxc_ref: &MxcUri = <&MxcUri>::from(mxc);
    if !mxc_ref.is_valid() { return Err("invalid mxc url".to_string()); }
    let supported = client.supported_versions().await.map_err(|e| e.to_string())?;
    let use_auth = ruma::api::client::authenticated_media::get_content::v1::Request::PATH_BUILDER
        .is_supported(&supported);
    if use_auth {
        let req = ruma::api::client::authenticated_media::get_content::v1::Request::from_uri(mxc_ref)
            .map_err(|e| e.to_string())?;
        let res = client.send(req).await.map_err(|e| e.to_string())?;
        Ok((res.file, res.content_type))
    } else {
        let req = get_content::v3::Request::from_url(mxc_ref).map_err(|e| e.to_string())?;
        let res = client.send(req).await.map_err(|e| e.to_string())?;
        Ok((res.file, res.content_type))
    }
}

/// [fetch_media_bytes_with_type] when only the bytes are wanted (decrypt,
/// sticker re-upload, console fetch).
#[allow(deprecated)]
pub(crate) async fn fetch_media_bytes(client: &Client, mxc: &str) -> Result<Vec<u8>, String> {
    fetch_media_bytes_with_type(client, mxc).await.map(|(bytes, _)| bytes)
}

// ──────────────── plain media download to a file ────────────────

// START_MEDIA_DOWNLOAD_REQUEST
/// purpose: The media download request from the Dart JSON body, so the shell
///   names the media it has and the file it wants, and the core owns the
///   authenticated Matrix request, the token refresh and the write.
/// input: request_json:
///   `{"mxc"?: "mxc://server/id", "url"?: "https://...", "dest": "/abs/path"}`
///   exactly one of `mxc`/`url` (a resolved Matrix media URL is accepted and
///   turned back into its mxc URI, see [`media_mxc_from_url`]); `dest` is the
///   file to write and is required.
/// output: `(mxc, dest)`, or a message naming the field that did not parse.
/// sideEffects: none.
// END_MEDIA_DOWNLOAD_REQUEST
pub(crate) fn media_download_request_from_json(
    request_json: &str,
) -> Result<(String, String), String> {
    let v: serde_json::Value = serde_json::from_str(request_json)
        .map_err(|e| format!("media download request is not JSON: {e}"))?;
    let obj = v
        .as_object()
        .ok_or("media download request must be a JSON object".to_string())?;
    let dest = obj
        .get("dest")
        .and_then(|d| d.as_str())
        .map(str::trim)
        .filter(|d| !d.is_empty())
        .ok_or("media download request needs a non-empty dest")?
        .to_owned();
    let mxc = match obj
        .get("mxc")
        .and_then(|m| m.as_str())
        .map(str::trim)
        .filter(|m| !m.is_empty())
    {
        Some(m) => m.to_owned(),
        None => {
            let url = obj
                .get("url")
                .and_then(|u| u.as_str())
                .map(str::trim)
                .filter(|u| !u.is_empty())
                .ok_or("media download request needs mxc or url")?;
            media_mxc_from_url(url)?
        }
    };
    Ok((mxc, dest))
}

// START_MEDIA_MXC_FROM_URL
/// purpose: The mxc URI a resolved Matrix media URL points at, so a caller
///   holding only the URL built for rendering can still download through the
///   core's authenticated request. Understands the authenticated
///   (`/_matrix/client/v1/media/download/...`) and legacy
///   (`/_matrix/media/v3/download/...`) shapes, plus their `/thumbnail/`
///   variants; a bare mxc URI passes through.
/// input: url: &str.
/// output: `mxc://<server>/<id>`, or a message when the URL is not Matrix media.
/// sideEffects: none.
// END_MEDIA_MXC_FROM_URL
pub(crate) fn media_mxc_from_url(url: &str) -> Result<String, String> {
    if url.starts_with("mxc://") {
        return Ok(url.to_owned());
    }
    let parsed = url::Url::parse(url).map_err(|e| format!("media url is not a URL: {e}"))?;
    let segments: Vec<&str> = parsed
        .path_segments()
        .map(|s| s.filter(|p| !p.is_empty()).collect())
        .unwrap_or_default();
    for marker in ["download", "thumbnail"] {
        if let Some(i) = segments.iter().position(|s| *s == marker) {
            if segments.len() >= i + 3 {
                return Ok(format!("mxc://{}/{}", segments[i + 1], segments[i + 2]));
            }
        }
    }
    Err(format!("not a Matrix media URL: {url}"))
}

/// purpose: Download one media item through [fetch_media_bytes_with_type] and
///   write it to `dest` (parent directories are created).
/// output: `(content_type, size)`, or the fetch/write error.
/// sideEffects: one homeserver request and one file write.
pub(crate) async fn download_media_to_file(
    client: &Client,
    mxc: &str,
    dest: &str,
) -> Result<(Option<String>, usize), String> {
    let (bytes, content_type) = fetch_media_bytes_with_type(client, mxc).await?;
    let path = Path::new(dest);
    if let Some(parent) = path.parent() {
        if !parent.as_os_str().is_empty() {
            std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
        }
    }
    write_whole(path, &bytes)?;
    Ok((content_type, bytes.len()))
}

// START_DOWNLOAD_MEDIA
/// purpose: Download Matrix media through the core's Matrix client (the
///   `GET /_matrix/client/v1/media/download` request the shell used to make
///   with `package:http` and a bearer token it read itself, REQ-MEDIA-039/041).
///   The core's request path owns the access-token refresh, so an expired
///   token is refreshed and the request retried here exactly as for `/sync`.
/// input: `request_json` as [`media_download_request_from_json`] reads it.
/// output: `{"path": "...", "content_type": "..."|null, "size": N}`, or
///   `{"error": "..."}`. The caller frees the string with `barechat_free_string`.
/// sideEffects: one request to the homeserver and one file write, inside `block_on`.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_download_media(
    handle: *mut BareChatClient,
    request_json: *const c_char,
) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    let request_json = ffi_core::cstr_arg!(bc, request_json).to_owned();
    let (mxc, dest) = match media_download_request_from_json(&request_json) {
        Ok(r) => r,
        Err(e) => {
            set_err(bc, &e);
            return err_json(&e);
        }
    };
    let client = match client_or_int(bc) {
        Ok(c) => c,
        Err(_) => return err_json("not logged in"),
    };
    match bc.rt.block_on(download_media_to_file(&client, &mxc, &dest)) {
        Ok((content_type, size)) => to_c_string(
            &serde_json::json!({"path": dest, "content_type": content_type, "size": size})
                .to_string(),
        ),
        Err(e) => {
            set_err(bc, &e);
            err_json(&e)
        }
    }
}
// END_DOWNLOAD_MEDIA

/// purpose: Whether [room] is encrypted, asked of the server when the store
///   does not know. Nothing is sent on a guess: no answer is an error.
pub(crate) async fn room_is_encrypted(room: &Room) -> Result<bool, String> {
    let state = room.latest_encryption_state().await.map_err(|e| format!("room encryption state: {e}"))?;
    if state.is_unknown() {
        return Err("room encryption state is not known".to_string());
    }
    Ok(state.is_encrypted())
}

/// Upload `data` into `room`, choosing the content shape the Matrix spec
/// wants for that room: plain `{"url": "mxc://..."}` for an unencrypted room
/// (byte-identical to barechat_upload_media's own request), or an encrypted
/// attachment `{"file": {url, key, iv, hashes, v}}` for an encrypted one. The
/// caller merges the returned JSON object straight into the message content
/// (or, for a thumbnail, into `info.thumbnail_url`/`info.thumbnail_file`) —
/// it never needs to know which shape it got.
///
/// Encrypted uploads deliberately send a generic content type instead of
/// `mime`/`filename`: those describe the *plaintext*, which already travels
/// inside the separately-E2EE'd message content (`info.mimetype`, `body`) —
/// repeating them on the upload request would leak them to the media repo a
/// second time, defeating part of the point of encrypting the attachment.
pub(crate) async fn upload_bytes_for_room(
    client: &Client,
    room: &Room,
    data: Vec<u8>,
    mime: String,
    filename: String,
) -> Result<String, String> {
    if room_is_encrypted(room).await? {
        let mut cursor = Cursor::new(data);
        let mut encryptor = AttachmentEncryptor::new(&mut cursor);
        let mut ciphertext = Vec::new();
        encryptor.read_to_end(&mut ciphertext).map_err(|e| e.to_string())?;
        let info: MediaEncryptionInfo = encryptor.finish();

        let mut req = create_content::v3::Request::new(ciphertext);
        req.content_type = Some("application/octet-stream".to_string());
        let response = client.send(req).await.map_err(|e| e.to_string())?;

        let mut file_json = serde_json::to_value(&info).map_err(|e| e.to_string())?;
        if let serde_json::Value::Object(ref mut map) = file_json {
            map.insert("url".to_string(), serde_json::json!(response.content_uri.to_string()));
        }
        Ok(serde_json::json!({"file": file_json}).to_string())
    } else {
        let mut req = create_content::v3::Request::new(data);
        req.content_type = Some(mime);
        if !filename.is_empty() { req.filename = Some(filename); }
        let response = client.send(req).await.map_err(|e| e.to_string())?;
        Ok(serde_json::json!({"url": response.content_uri.to_string()}).to_string())
    }
}

/// Like barechat_upload_media, but room-aware: see upload_bytes_for_room for
/// the plain-vs-encrypted decision. Used by chat_controller.dart's sendMedia
/// for every timeline attachment (image/video/file/sticker thumbnail) instead
/// of barechat_upload_media, which stays exactly as it was for call sites
/// that intentionally never want per-room encryption (room/user avatars,
/// sticker-pack import — those live in room/profile *state*, not the
/// encrypted timeline). Same "upload" job-slot name as barechat_upload_media
/// (never called concurrently with it — sendMedia always awaits one upload
/// at a time, same as before this fix).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_upload_media_for_room(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    data: *const u8,
    len: i32,
    mime_type: *const c_char,
    filename: *const c_char,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    // REQ-ROOM-046: the job slot is named by the caller, one per call.
    let op = ffi_core::cstr_arg!(bc, op).to_owned();
    let room = match room_or_int(bc, ffi_core::cstr_arg!(bc, room_id)) { Ok(r) => r, Err(e) => return e };
    let mime_str = ffi_core::cstr_arg!(bc, mime_type).to_owned();
    let fname = if filename.is_null() { String::new() } else { ffi_core::cstr_arg!(bc, filename).to_owned() };
    let Some(data_vec) = unsafe { ffi_bytes(data, len) }.map(<[u8]>::to_vec) else { return -1 };
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return -1 };

    spawn_async_job(bc, &op, async move {
        upload_bytes_for_room(&client, &room, data_vec, mime_str, fname).await
    })
}

/// Fixes chat_controller.dart's sendSticker, which previously always
/// referenced a sticker via plain `content.url` regardless of room
/// encryption — the sticker itself was already uploaded once, unencrypted,
/// when its pack was imported (barechat_upload_media, a plain upload since a
/// pack isn't timeline content), so it can't retroactively become an
/// encrypted attachment in place. For an encrypted room, this re-downloads
/// that plain upload once and re-encrypts+re-uploads it fresh (new random
/// key/iv, same as any other encrypted attachment) via
/// upload_bytes_for_room. For an unencrypted room it's a pure passthrough —
/// `{"url": mxc_url}` with no extra network round trip — so the common case
/// is unchanged.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_prepare_sticker_media(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    mxc_url: *const c_char,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    // REQ-ROOM-046: the job slot is named by the caller, one per call.
    let op = ffi_core::cstr_arg!(bc, op).to_owned();
    let room = match room_or_int(bc, ffi_core::cstr_arg!(bc, room_id)) { Ok(r) => r, Err(e) => return e };
    let mxc = ffi_core::cstr_arg!(bc, mxc_url).to_owned();
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return -1 };

    spawn_async_job(bc, &op, async move {
        if !room_is_encrypted(&room).await? {
            return Ok(serde_json::json!({"url": mxc}).to_string());
        }
        let plain_bytes = fetch_media_bytes(&client, &mxc).await?;
        upload_bytes_for_room(&client, &room, plain_bytes, String::new(), String::new()).await
    })
}

/// Downloads an attachment (decrypting an encrypted one), writing the
/// plaintext to a local cache file and returning its path — every player
/// opens a file, never an address. `file_json` is what [attachment_to_file]
/// reads, or a send still on the device. Idempotent: a second call for the same mxc id is a cache
/// hit (no re-download, no re-decrypt).
///
/// Async-job pattern like barechat_upload_media: returns immediately, poll
/// via barechat_job_poll(handle, "decrypt_media:<job_id>"). `job_id` is
/// caller-supplied (the Dart side uses the event id) rather than a fixed
/// string — concurrently decrypting media for two different messages (e.g.
/// scrolling a timeline with several encrypted images in view) would
/// otherwise collide on one job slot, since spawn_async_job aborts whatever
/// job was previously running under the same op name.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_decrypt_media(
    handle: *mut BareChatClient,
    job_id: *const c_char,
    file_json: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let job = ffi_core::cstr_arg!(bc, job_id).to_owned();
    let file_str = ffi_core::cstr_arg!(bc, file_json).to_owned();
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return -1 };
    let cache_dir = media_cache_dir(bc);
    let archive_dir = media_archive_dir(bc);
    let archive_key = media_archive_key(bc);
    let plain_dir = media_plain_dir(bc);
    // Optional room attribution (index for forget-room erase); not part of EncryptedFile.
    let room_hint: Option<String> = serde_json::from_str::<serde_json::Value>(&file_str)
        .ok()
        .and_then(|v| v.get("room_id").and_then(|r| r.as_str()).map(str::to_owned));

    // Event attribution: explicit "event_id" or the job id's event prefix.
    let event_hint: Option<String> = serde_json::from_str::<serde_json::Value>(&file_str)
        .ok()
        .and_then(|v| v.get("event_id").and_then(|r| r.as_str()).map(str::to_owned))
        .or_else(|| job.split(':').next().filter(|e| e.starts_with('$')).map(str::to_owned));

    let ext_hint: Option<String> = serde_json::from_str::<serde_json::Value>(&file_str)
        .ok()
        .and_then(|v| v.get("ext").and_then(|e| e.as_str()).map(str::to_owned));

    let op = format!("decrypt_media:{}", job);
    // A send still on the device: `{"url": <local name>}`, no keys, and the
    // bytes are written as a working copy only (the queue keeps them).
    let local = serde_json::from_str::<serde_json::Value>(&file_str)
        .ok()
        .and_then(|v| v.get("url").and_then(|u| u.as_str()).filter(|u| crate::local_media::is_local(u)).map(str::to_owned));
    if let Some(url) = local {
        let (db, key) = (bc.db_path.clone(), bc.store_key);
        spawn_async_job(bc, &op, async move {
            let path = plain_dir.join(sanitize_cache_key(&url));
            if !path.is_file() {
                let room = room_hint.unwrap_or_default();
                let bytes = crate::local_media::read(&client, &url, db.as_deref(), key.as_ref(), &room).await?;
                std::fs::create_dir_all(&plain_dir).map_err(|e| e.to_string())?;
                write_whole(&path, &bytes)?;
            }
            let path = named_for_player(path, ext_hint.as_deref());
            Ok(serde_json::json!({"path": path.to_string_lossy()}).to_string())
        });
        return 0;
    }
    spawn_async_job(bc, &op, async move {
        let key = archive_key.ok_or_else(|| "no media key".to_string())?;
        let dirs = MediaDirs { cache: cache_dir, archive: archive_dir, plain: plain_dir };
        let path = attachment_to_file(&client, &dirs, &key, &file_str, room_hint.as_deref(), event_hint.as_deref()).await?;
        Ok(serde_json::json!({"path": path.to_string_lossy()}).to_string())
    })
}

// START_ATTACHMENT_TO_FILE
/// purpose: One way from an attachment to a file a player can open, encrypted
///   or not: the authenticated download, the encrypted cache, a working copy.
/// input: file_json: the event's `file` object, or `{"url": "mxc://..."}` (no
///   `key`) for an attachment sent without encryption; room/event: index hints.
///   `ext` asks for the copy under a name with that extension.
/// output: path of the plaintext working copy, or why there is none.
/// sideEffects: at most one media request; writes cache, archive, working copy.
// END_ATTACHMENT_TO_FILE
pub(crate) async fn attachment_to_file(
    client: &Client,
    dirs: &MediaDirs,
    key: &[u8; 32],
    file_json: &str,
    room: Option<&str>,
    event: Option<&str>,
) -> Result<std::path::PathBuf, String> {
    let value: serde_json::Value = serde_json::from_str(file_json).map_err(|e| e.to_string())?;
    let ext = value.get("ext").and_then(|e| e.as_str());
    let file: Option<EncryptedFile> = match value.get("key") {
        Some(_) => Some(serde_json::from_value(value.clone()).map_err(|e| e.to_string())?),
        None => None,
    };
    let url = match &file {
        Some(f) => f.url.to_string(),
        None => value.get("url").and_then(|u| u.as_str()).filter(|u| u.starts_with("mxc://"))
            .ok_or_else(|| "not an attachment".to_string())?.to_owned(),
    };
    let entry = media_entry(&url, &value);
    let kept = media_cached_path(dirs, key, &entry)
        .or_else(|| copy_kept_by_address(dirs, key, &entry, file.as_ref()?));
    if let Some(p) = kept {
        index_existing_media(dirs, key, &url, room, event);
        return Ok(named_for_player(p, ext));
    }

    let mut bytes = fetch_media_bytes(client, &url).await?;
    if let Some(file) = file {
        let info: MediaEncryptionInfo = file.into();
        let mut cursor = Cursor::new(bytes);
        let mut decryptor = AttachmentDecryptor::new(&mut cursor, info).map_err(|e| e.to_string())?;
        let mut plaintext = Vec::new();
        decryptor.read_to_end(&mut plaintext).map_err(|e| e.to_string())?;
        bytes = plaintext;
    }
    let cache_path = store_decrypted_media_for(dirs, key, &entry, room, event, &bytes)?;
    // REQ-PLAT-026: this cache directory otherwise grows without bound
    // for the lifetime of the account — every attachment ever opened
    // stayed decrypted on disk forever, with no eviction of any kind.
    // Cap it after every new write, so ordinary use naturally keeps it
    // bounded instead of only shrinking via the explicit "Clear cache"
    // action below.
    enforce_media_cache_cap(&dirs.cache, MEDIA_CACHE_MAX_BYTES);
    Ok(named_for_player(cache_path, ext))
}

// START_MEDIA_ENTRY
/// purpose: The name the copies of an attachment are kept under. The address is
///   the server's word and says nothing of the contents, so the name of an
///   encrypted attachment carries what its sender said of them (key, counter,
///   checksum), and an unencrypted one is kept apart from every encrypted one.
/// input: url: the mxc address; file_json: what [attachment_to_file] takes
/// output: `<address>#<what binds the copy>`; an address holds no `#`
// END_MEDIA_ENTRY
pub(crate) fn media_entry(url: &str, file_json: &serde_json::Value) -> String {
    if file_json.get("key").is_none() {
        return format!("{url}#open");
    }
    let said = |at: &str| file_json.pointer(at).cloned().unwrap_or_default();
    let bound = serde_json::json!([said("/key/k"), said("/iv"), said("/hashes/sha256")]);
    format!("{url}#{}", archive_file_name(&bound.to_string()))
}

/// The address of an entry; 0.7.0 kept copies under the address itself.
fn entry_address(entry: &str) -> &str {
    entry.rsplit_once('#').map_or(entry, |(url, _)| url)
}

/// A copy 0.7.0 kept under the address alone, taken over under its entry name
/// when it is what this sender encrypted; else it is left out.
fn copy_kept_by_address(
    dirs: &MediaDirs,
    key: &[u8; 32],
    entry: &str,
    file: &EncryptedFile,
) -> Option<std::path::PathBuf> {
    let url = entry_address(entry);
    let plain = archive_get(&dirs.cache, key, url).or_else(|| archive_get(&dirs.archive, key, url))?;
    if !was_encrypted_as(&plain, file) {
        return None;
    }
    let path = store_decrypted_media_for(dirs, key, entry, None, None, &plain).ok()?;
    for dir in [&dirs.cache, &dirs.archive, &dirs.plain] {
        let _ = std::fs::remove_file(dir.join(archive_file_name(url)));
    }
    Some(path)
}

/// Whether encrypting `plain` as `file` says gives the bytes of its checksum.
/// The cipher (AES-CTR) is its own inverse, so the decryptor makes them; it
/// ends with an error, as its input is not what the checksum is of.
fn was_encrypted_as(plain: &[u8], file: &EncryptedFile) -> bool {
    use ruma::events::room::{EncryptedFileHash, EncryptedFileHashAlgorithm};
    use sha2::Digest;
    let info: MediaEncryptionInfo = file.clone().into();
    let Some(EncryptedFileHash::Sha256(expected)) = info.hashes.get(&EncryptedFileHashAlgorithm::Sha256) else {
        return false;
    };
    let expected = expected.clone().into_inner();
    let mut input = Cursor::new(plain);
    let Ok(mut cipher) = AttachmentDecryptor::new(&mut input, info) else { return false };
    let mut sum = sha2::Sha256::new();
    let mut buf = vec![0u8; 64 * 1024];
    while let Ok(n) = cipher.read(&mut buf) {
        if n == 0 {
            break;
        }
        sum.update(&buf[..n]);
    }
    sum.finalize().as_slice() == expected.as_slice()
}

/// The working copy under a name carrying `ext`, for a player that goes by the
/// name: a hard link beside the copy, so the disk holds it once. The copy
/// itself where `ext` is not an extension.
pub(crate) fn named_for_player(path: std::path::PathBuf, ext: Option<&str>) -> std::path::PathBuf {
    let Some(ext) = ext.filter(|e| {
        (1..=8).contains(&e.len()) && e.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit())
    }) else {
        return path;
    };
    let named = path.with_extension(ext);
    if named.is_file() || std::fs::hard_link(&path, &named).is_ok() {
        return named;
    }
    // No hard links here. Android forbids them, and its player reads the contents.
    if cfg!(target_os = "android") || std::fs::copy(&path, &named).is_err() {
        return path;
    }
    named
}

/// REQ-PLAT-026: the default cap [enforce_media_cache_cap] enforces on
/// [media_cache_dir] after every new decrypt. 400 MiB mirrors matrix-sdk's
/// own `MediaRetentionPolicy::default().max_cache_size`
/// (matrix-sdk-base-0.18.0/src/media/store/media_retention_policy.rs) —
/// this app's *plain* (non-encrypted) media never goes through that policy
/// at all (BareChat fetches media with its own requests rather
/// than routing them through matrix-sdk's own `Client::media()` store), so
/// this cap is this app's only line of defense against unbounded on-disk
/// media growth, for the one place media is actually cached to disk.
pub(crate) const MEDIA_CACHE_MAX_BYTES: u64 = 400 * 1024 * 1024;

/// Sum of file sizes directly under `dir` (media_cache_dir is always a flat
/// directory of cache files — see sanitize_cache_key — never recursed into).
pub(crate) fn media_cache_total_size(dir: &Path) -> u64 {
    let entries = match std::fs::read_dir(dir) { Ok(e) => e, Err(_) => return 0 };
    entries
        .flatten()
        .filter_map(|entry| entry.metadata().ok())
        .filter(|meta| meta.is_file())
        .map(|meta| meta.len())
        .sum()
}

/// Evicts the least-recently-modified files under `dir` first until its
/// total size is at or below `max_bytes`. barechat_decrypt_media never
/// rewrites an existing cache hit (it returns early on `cache_path.is_file()`
/// above), so a file's mtime is effectively "when it was first decrypted",
/// making oldest-mtime-first a reasonable least-recently-used proxy without
/// needing a separate access-time index. Best-effort: any read/delete
/// failure for one file is skipped rather than aborting the whole pass — a
/// cache that's merely still a bit over-size until the next call is a much
/// smaller problem than one this routine can panic or wedge on.
pub(crate) fn enforce_media_cache_cap(dir: &std::path::Path, max_bytes: u64) {
    let entries = match std::fs::read_dir(dir) { Ok(e) => e, Err(_) => return };
    let mut files: Vec<(std::path::PathBuf, u64, std::time::SystemTime)> = entries
        .flatten()
        .filter_map(|entry| {
            let meta = entry.metadata().ok()?;
            if !meta.is_file() { return None; }
            let mtime = meta.modified().unwrap_or(std::time::SystemTime::UNIX_EPOCH);
            Some((entry.path(), meta.len(), mtime))
        })
        .collect();

    let mut total: u64 = files.iter().map(|(_, size, _)| size).sum();
    if total <= max_bytes { return; }

    files.sort_by_key(|(_, _, mtime)| *mtime);
    for (path, size, _) in files {
        if total <= max_bytes { break; }
        if std::fs::remove_file(&path).is_ok() {
            total = total.saturating_sub(size);
        }
    }
}

/// Total bytes currently used by the decrypted-media cache for the account
/// behind `handle` (REQ-PLAT-026: lets Settings show a real, computed
/// storage number instead of leaving BareChat's on-disk footprint opaque).
/// Synchronous — a local directory walk with no network or store-lock
/// contention, so no job/poll round trip is needed here (mirrors
/// barechat_is_logged_in/barechat_user_id, the other synchronous readers of
/// `handle`). Clamped to i32::MAX; in practice this is always <=
/// MEDIA_CACHE_MAX_BYTES (400 MiB) once a decrypt has run at least once,
/// which is far below that ceiling.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_media_cache_size(handle: *mut BareChatClient) -> i32 {
    let bc = handle_ref!(handle, -1);
    media_cache_total_size(&media_cache_dir(bc)).min(i32::MAX as u64) as i32
}

/// Deletes every file in the decrypted-media cache and returns the number of
/// bytes freed. REQ-PLAT-026's "Clear cache" action: room_settings.dart used
/// to show an honest "there is no manual purge" message because there
/// genuinely was no purge API — this is that API. Safe to call any time:
/// barechat_decrypt_media re-downloads and re-decrypts on the next access to
/// any attachment whose cache file this removes, so nothing is permanently
/// lost, only re-fetched on demand.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_clear_media_cache(handle: *mut BareChatClient) -> i32 {
    let bc = handle_ref!(handle, -1);
    let dir = media_cache_dir(bc);
    let freed = remove_all_files(&dir) + wipe_plain_dir(&media_plain_dir(bc));
    freed.min(i32::MAX as u64) as i32
}

/// Prunes the decrypted-media cache dir (see [media_cache_dir]) using
/// age- and/or size-based criteria (REQ-MEDIA-031, issue #2592) —
/// complementary to [enforce_media_cache_cap] above (pure size-based LRU,
/// always run automatically after every decrypt): this one is invoked
/// on-demand (see main.dart's startup sweep) and adds an age cutoff
/// enforce_media_cache_cap doesn't have.
///
/// Removes any cached file older than `max_age_secs` (0 = no age limit),
/// then — if the directory is still over `max_total_mb` megabytes
/// (0 = no size limit) — removes further files, oldest-first by mtime,
/// until it's back under the cap. Purely local file I/O (no network), so
/// this runs synchronously rather than through the async-job/poll pattern
/// the network-touching functions above use.
///
/// Returns the number of files removed, or -1 if the cache directory
/// itself couldn't be read (a failure to remove one individual file is
/// not fatal — best-effort, mirroring this cache's own fail-soft
/// conventions elsewhere).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_prune_media_cache(
    handle: *mut BareChatClient,
    max_age_secs: i32,
    max_total_mb: i32,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let dir = media_cache_dir(bc);
    prune_media_cache_dir(&dir, max_age_secs, max_total_mb)
}

/// The body of [barechat_prune_media_cache], split out so it can be tested
/// against a plain directory. It only ever looks at `dir` (the cache); the
/// permanent archive lives in a sibling directory ([media_archive_dir]) that
/// this function is never given.
pub(crate) fn prune_media_cache_dir(dir: &Path, max_age_secs: i32, max_total_mb: i32) -> i32 {
    let entries = match std::fs::read_dir(dir) {
        Ok(e) => e,
        Err(_) => return -1,
    };

    let now = std::time::SystemTime::now();
    let mut files: Vec<(std::path::PathBuf, std::time::SystemTime, u64)> = Vec::new();
    for entry in entries.flatten() {
        let meta = match entry.metadata() { Ok(m) => m, Err(_) => continue };
        if !meta.is_file() { continue; }
        let modified = meta.modified().unwrap_or(now);
        files.push((entry.path(), modified, meta.len()));
    }

    let mut removed = 0i32;
    if max_age_secs > 0 {
        let max_age = std::time::Duration::from_secs(max_age_secs as u64);
        files.retain(|(path, modified, _)| {
            let age = now.duration_since(*modified).unwrap_or(std::time::Duration::ZERO);
            if age <= max_age { return true; }
            if std::fs::remove_file(path).is_ok() { removed += 1; }
            false
        });
    }

    if max_total_mb > 0 {
        let cap_bytes = (max_total_mb as u64).saturating_mul(1024 * 1024);
        let mut total: u64 = files.iter().map(|(_, _, len)| *len).sum();
        if total > cap_bytes {
            // Oldest-first, so the most recently viewed attachments (most
            // likely to be viewed again — e.g. still visible in a scrolled
            // timeline) are the last to go.
            files.sort_by_key(|(_, modified, _)| *modified);
            for (path, _, len) in files {
                if total <= cap_bytes { break; }
                if std::fs::remove_file(&path).is_ok() {
                    removed += 1;
                    total = total.saturating_sub(len);
                }
            }
        }
    }

    removed
}

// ---------------------------------------------------------------------------
// Permanent encrypted media archive (docs/adr-local-history.md, D6/D7).
//
// Separate from the cache above: a sibling directory `media_archive` that
// enforce_media_cache_cap, prune_media_cache_dir and barechat_clear_media_cache
// are never pointed at. Only barechat_delete_media_archive removes files
// from it. Each file is `nonce(12) || ChaCha20-Poly1305(plaintext)` under a
// 32-byte key; the file name is the hex SHA-256 of the entry's key string.
// ---------------------------------------------------------------------------


/// The three on-disk media locations of one account.
pub(crate) struct MediaDirs {
    pub(crate) cache: std::path::PathBuf,
    pub(crate) archive: std::path::PathBuf,
    /// Plaintext working copies for consumers that need a file path.
    pub(crate) plain: std::path::PathBuf,
}

/// purpose: A file that readers take as ready once it exists (`is_file()`,
///   a player) appears whole: written beside [path] and renamed over it.
/// output: the write or rename error; no partial file is left.
pub(crate) fn write_whole(path: &Path, bytes: &[u8]) -> Result<(), String> {
    static NEXT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
    let n = NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    let mut name = path.file_name().unwrap_or_default().to_os_string();
    name.push(format!(".{}-{n}.part", std::process::id()));
    let part = path.with_file_name(name);
    write_private(&part, bytes)
        .and_then(|()| std::fs::rename(&part, path))
        .map_err(|e| {
            let _ = std::fs::remove_file(&part);
            e.to_string()
        })
}

/// Writes a new file its owner alone can read: what the core puts on disk may
/// land in a directory other users of the machine can reach.
fn write_private(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    use std::io::Write;
    let _ = std::fs::remove_file(path);
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    options.open(path)?.write_all(bytes)
}

pub(crate) fn media_plain_dir(bc: &BareChatClient) -> std::path::PathBuf {
    let dir = match &bc.db_path {
        Some(p) => Path::new(p).join("media_plain"),
        None => std::env::temp_dir().join("barechat_media_plain"),
    };
    let _ = std::fs::create_dir_all(&dir);
    dir
}

/// Decrypted media never rests as plaintext: `dirs.cache` and `dirs.archive`
/// hold only ChaCha20-Poly1305 blobs under the store-derived key (the archive
/// format). A plaintext working copy exists in `dirs.plain` only because the
/// Dart consumers (video player, share, open-with) need a file path; that
/// directory is wiped at every client init and by the clear-cache action.
///
/// A copy is found by its entry name ([media_entry]), never by the address.
pub(crate) fn media_cached_path(dirs: &MediaDirs, key: &[u8; 32], entry: &str) -> Option<std::path::PathBuf> {
    let p = dirs.plain.join(archive_file_name(entry));
    if p.is_file() { return Some(p); }
    let plain = match archive_get(&dirs.cache, key, entry) {
        Some(b) => b,
        None => {
            let b = archive_get(&dirs.archive, key, entry)?;
            let _ = archive_put(&dirs.cache, key, entry, &b);
            b
        }
    };
    std::fs::create_dir_all(&dirs.plain).ok()?;
    write_whole(&p, &plain).ok()?;
    Some(p)
}

pub(crate) fn media_room_index_key(room: &str) -> String { format!("roomidx:{}", room) }

/// Serialises room-index read-modify-write cycles.
pub(crate) static MEDIA_INDEX_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

pub(crate) fn media_event_index_key(event: &str) -> String { format!("evidx:{}", event) }
pub(crate) fn media_url_index_key(url: &str) -> String { format!("urlidx:{}", url) }
/// The entry names kept for one address: an erase is asked for by the address.
pub(crate) fn media_entries_index_key(url: &str) -> String { format!("entryidx:{}", url) }

pub(crate) fn index_load(dirs: &MediaDirs, key: &[u8; 32], ik: &str) -> Vec<String> {
    archive_get(&dirs.archive, key, ik)
        .and_then(|b| serde_json::from_slice(&b).ok())
        .unwrap_or_default()
}

/// Persists an index list; an empty list removes the entry. Callers hold MEDIA_INDEX_LOCK.
pub(crate) fn index_save(dirs: &MediaDirs, key: &[u8; 32], ik: &str, list: &[String]) {
    if list.is_empty() {
        let _ = std::fs::remove_file(dirs.archive.join(archive_file_name(ik)));
    } else if let Ok(b) = serde_json::to_vec(list) {
        let _ = archive_put(&dirs.archive, key, ik, &b);
    }
}

pub(crate) fn index_add(dirs: &MediaDirs, key: &[u8; 32], ik: &str, item: &str) {
    let mut l = index_load(dirs, key, ik);
    if !l.iter().any(|u| u == item) {
        l.push(item.to_string());
        index_save(dirs, key, ik, &l);
    }
}

pub(crate) fn store_decrypted_media(dirs: &MediaDirs, key: &[u8; 32], entry: &str, room: Option<&str>, plain: &[u8]) -> Result<std::path::PathBuf, String> {
    store_decrypted_media_for(dirs, key, entry, room, None, plain)
}

/// Stores the decrypted media under its entry name and records it in the
/// persistent encrypted indexes: address -> entries, room -> addresses,
/// event -> addresses and address -> the index entries holding it (so an erase
/// keeps every index in sync). The indexes come first: a copy no index knows
/// would outlive its erase.
pub(crate) fn store_decrypted_media_for(dirs: &MediaDirs, key: &[u8; 32], entry: &str, room: Option<&str>, event: Option<&str>, plain: &[u8]) -> Result<std::path::PathBuf, String> {
    let url = entry_address(entry);
    if entry != url {
        let _g = MEDIA_INDEX_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        index_add(dirs, key, &media_entries_index_key(url), entry);
    }
    index_existing_media(dirs, key, url, room, event);
    archive_put(&dirs.cache, key, entry, plain)?;
    let _ = archive_put(&dirs.archive, key, entry, plain);
    std::fs::create_dir_all(&dirs.plain).map_err(|e| e.to_string())?;
    let p = dirs.plain.join(archive_file_name(entry));
    write_whole(&p, plain)?;
    Ok(p)
}

/// Attributes already-cached media to a room/event (an open from outside the
/// chat view may be the first call that knows them).
pub(crate) fn index_existing_media(dirs: &MediaDirs, key: &[u8; 32], url: &str, room: Option<&str>, event: Option<&str>) {
    let _g = MEDIA_INDEX_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let uk = media_url_index_key(url);
    for ik in [room.filter(|r| !r.is_empty()).map(media_room_index_key), event.filter(|e| !e.is_empty()).map(media_event_index_key)].into_iter().flatten() {
        index_add(dirs, key, &ik, url);
        index_add(dirs, key, &uk, &ik);
    }
}

/// Deletes the cache blob, archive blob and plaintext working copy of every
/// entry of each url and drops it from every index. Caller holds MEDIA_INDEX_LOCK.
/// Returns how many urls had anything removed.
pub(crate) fn erase_media_urls_locked(dirs: &MediaDirs, key: &[u8; 32], urls: &[String]) -> usize {
    let mut n = 0;
    for u in urls {
        let mut any = false;
        let uk = media_url_index_key(u);
        for ik in index_load(dirs, key, &uk) {
            let rest: Vec<String> = index_load(dirs, key, &ik).into_iter().filter(|x| x != u).collect();
            index_save(dirs, key, &ik, &rest);
        }
        index_save(dirs, key, &uk, &[]);
        let entries = media_entries_index_key(u);
        let mut names = vec![archive_file_name(u)];
        names.extend(index_load(dirs, key, &entries).iter().map(|entry| archive_file_name(entry)));
        index_save(dirs, key, &entries, &[]);
        for name in names {
            for dir in [&dirs.cache, &dirs.archive, &dirs.plain] {
                if std::fs::remove_file(dir.join(&name)).is_ok() { any = true; }
            }
            // the player's names of the working copy
            let named = format!("{name}.");
            for file in std::fs::read_dir(&dirs.plain).into_iter().flatten().flatten() {
                if file.file_name().to_string_lossy().starts_with(&named) {
                    let _ = std::fs::remove_file(file.path());
                }
            }
        }
        if any { n += 1; }
    }
    n
}

pub(crate) fn erase_media_urls(dirs: &MediaDirs, key: &[u8; 32], urls: &[String]) -> usize {
    let _g = MEDIA_INDEX_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    erase_media_urls_locked(dirs, key, urls)
}

/// Erases every indexed media of `room`, then the index entry itself.
pub(crate) fn erase_room_media(dirs: &MediaDirs, key: &[u8; 32], room: &str) -> usize {
    let _g = MEDIA_INDEX_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let ik = media_room_index_key(room);
    let urls = index_load(dirs, key, &ik);
    let n = erase_media_urls_locked(dirs, key, &urls);
    index_save(dirs, key, &ik, &[]);
    n
}

/// Erases every indexed media of one event (used when it is redacted).
pub(crate) fn erase_event_media(dirs: &MediaDirs, key: &[u8; 32], event: &str) -> usize {
    let _g = MEDIA_INDEX_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let ik = media_event_index_key(event);
    let urls = index_load(dirs, key, &ik);
    let n = erase_media_urls_locked(dirs, key, &urls);
    index_save(dirs, key, &ik, &[]);
    n
}

/// Reads one raw sync timeline event; when it is a redaction (or an event
/// already carrying `redacted_because`) erases the target's indexed media — but
/// only when the redaction's sender is this account's own user id. A foreign
/// redaction (even one authored by the original event's sender) erases nothing:
/// the media cache, archive, plain working copy and the room/event indexes stay
/// intact. Works from disk state only, so it also applies redactions that arrive
/// in the first sync after the app was closed.
/// `own_user` is this account's Matrix user id (from `client.user_id()`).
pub(crate) fn erase_media_for_raw_event(dirs: &MediaDirs, key: &[u8; 32], raw: &str, own_user: &str) -> usize {
    let Ok(v) = serde_json::from_str::<serde_json::Value>(raw) else { return 0 };
    let target = if v["type"] == "m.room.redaction" {
        if v["sender"].as_str() != Some(own_user) { return 0; }
        v["redacts"].as_str().or_else(|| v["content"]["redacts"].as_str()).map(str::to_owned)
    } else if v["unsigned"].get("redacted_because").is_some() {
        if v["unsigned"]["redacted_because"]["sender"].as_str() != Some(own_user) { return 0; }
        v["event_id"].as_str().map(str::to_owned)
    } else { None };
    match target { Some(t) if !t.is_empty() => erase_event_media(dirs, key, &t), _ => 0 }
}

/// Paths and key of an account's media store without a live handle.
pub(crate) fn media_store_for(db_path: Option<&str>, store_key: Option<[u8; 32]>) -> Option<(MediaDirs, [u8; 32])> {
    let base = db_path.map(|p| Path::new(p).to_path_buf());
    let sub = |n: &str, t: &str| match &base { Some(b) => b.join(n), None => std::env::temp_dir().join(t) };
    let dirs = MediaDirs {
        cache: sub("media_cache", "barechat_media_cache"),
        archive: sub("media_archive", "barechat_media_archive"),
        plain: sub("media_plain", "barechat_media_plain"),
    };
    let key = match store_key {
        Some(k) => k,
        None => archive_key_from_file(&base.unwrap_or_else(std::env::temp_dir).join("media_archive.key"))?,
    };
    Some((dirs, key))
}

/// Every timeline event of every sync (including the first one after the app
/// was closed) is checked for redactions of indexed media.
pub(crate) fn register_media_redaction_handler(client: &Client, db_path: Option<&str>, store_key: Option<[u8; 32]>, state: Arc<AccountState>) {
    client.add_event_handler(move |ev: matrix_sdk::ruma::events::room::member::SyncRoomMemberEvent| {
        let state = state.clone();
        async move {
            // A member event for a user: re-query their devices on the next send
            // (this account's throttle only, REQ-E2EE-029).
            mark_recipient_stale(&state, ev.state_key().as_str());
        }
    });
    let db = db_path.map(str::to_owned);
    let own_user = client.user_id().map(|u| u.to_string()).unwrap_or_default();
    client.add_event_handler(move |raw: matrix_sdk::ruma::serde::Raw<matrix_sdk::ruma::events::AnySyncTimelineEvent>| {
        let db = db.clone();
        let own_user = own_user.clone();
        async move {
            if let Some((dirs, key)) = media_store_for(db.as_deref(), store_key) {
                erase_media_for_raw_event(&dirs, &key, raw.json().get(), &own_user);
            }
        }
    });
}

pub(crate) fn remove_legacy_plain_cache(dir: &Path) {
    if let Ok(rd) = std::fs::read_dir(dir) {
        for e in rd.flatten() {
            let name = e.file_name().to_string_lossy().into_owned();
            let blob = name.len() == 64 && name.chars().all(|c| c.is_ascii_hexdigit());
            if !blob && e.path().is_file() { let _ = std::fs::remove_file(e.path()); }
        }
    }
}

pub(crate) fn wipe_plain_dir(dir: &Path) -> u64 {
    // A name with an extension is a player's link to the copy beside it: its
    // bytes are not freed a second time.
    let linked: u64 = std::fs::read_dir(dir).into_iter().flatten().flatten()
        .filter(|e| e.path().extension().is_some())
        .filter_map(|e| e.metadata().ok().map(|m| m.len()))
        .sum();
    remove_all_files(dir).saturating_sub(linked)
}

pub(crate) fn media_dirs(bc: &BareChatClient) -> MediaDirs {
    MediaDirs { cache: media_cache_dir(bc), archive: media_archive_dir(bc), plain: media_plain_dir(bc) }
}

/// Dart: removes cache, archive and plaintext copies of the given mxc urls
/// (JSON array) — called where a message is erased locally. Returns the count.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_erase_media(handle: *mut BareChatClient, urls_json: *const c_char) -> i32 {
    if handle.is_null() || urls_json.is_null() { return -1; }
    let bc = handle_ref!(handle, -1);
    let urls: Vec<String> = match serde_json::from_str(unsafe { cstr(urls_json) }) { Ok(u) => u, Err(_) => return -1 };
    let Some(key) = media_archive_key(bc) else { return -1 };
    erase_media_urls(&media_dirs(bc), &key, &urls) as i32
}

/// Dart: removes every media of a forgotten room. Returns the count.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_erase_room_media(handle: *mut BareChatClient, room_id: *const c_char) -> i32 {
    if handle.is_null() || room_id.is_null() { return -1; }
    let bc = handle_ref!(handle, -1);
    let Some(key) = media_archive_key(bc) else { return -1 };
    erase_room_media(&media_dirs(bc), &key, unsafe { cstr(room_id) }) as i32
}


pub(crate) fn media_archive_dir(bc: &BareChatClient) -> std::path::PathBuf {
    let dir = match &bc.db_path {
        Some(p) => Path::new(p).join("media_archive"),
        None => std::env::temp_dir().join("barechat_media_archive"),
    };
    let _ = std::fs::create_dir_all(&dir);
    dir
}

/// The archive key: the store key when the account has one, otherwise a random
/// key kept in `media_archive.key` next to the store (created on first use).
pub(crate) fn media_archive_key(bc: &BareChatClient) -> Option<[u8; 32]> {
    if let Some(k) = bc.store_key {
        return Some(k);
    }
    let base = match &bc.db_path {
        Some(p) => Path::new(p).to_path_buf(),
        None => std::env::temp_dir(),
    };
    archive_key_from_file(&base.join("media_archive.key"))
}

pub(crate) fn archive_key_from_file(path: &Path) -> Option<[u8; 32]> {
    if let Ok(bytes) = std::fs::read(path) {
        if let Ok(k) = <[u8; 32]>::try_from(bytes.as_slice()) {
            return Some(k);
        }
    }
    use chacha20poly1305::aead::{rand_core::RngCore, OsRng};
    let mut k = [0u8; 32];
    OsRng.fill_bytes(&mut k);
    if let Some(parent) = path.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    crate::client_build::write_file_replacing(path, &k).ok()?;
    Some(k)
}

pub(crate) fn archive_file_name(entry_key: &str) -> String {
    use sha2::Digest;
    let digest = sha2::Sha256::digest(entry_key.as_bytes());
    digest.iter().map(|b| format!("{:02x}", b)).collect()
}

pub(crate) fn archive_put(dir: &Path, key: &[u8; 32], entry_key: &str, plaintext: &[u8]) -> Result<(), String> {
    use chacha20poly1305::{aead::{Aead, AeadCore, KeyInit, OsRng}, ChaCha20Poly1305, Key};
    std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    let cipher = ChaCha20Poly1305::new(Key::from_slice(key));
    let nonce = ChaCha20Poly1305::generate_nonce(&mut OsRng);
    let ct = cipher.encrypt(&nonce, plaintext).map_err(|_| "archive encryption failed".to_string())?;
    let mut out = nonce.to_vec();
    out.extend_from_slice(&ct);
    std::fs::write(dir.join(archive_file_name(entry_key)), out).map_err(|e| e.to_string())
}

pub(crate) fn archive_get(dir: &Path, key: &[u8; 32], entry_key: &str) -> Option<Vec<u8>> {
    use chacha20poly1305::{aead::{Aead, KeyInit}, ChaCha20Poly1305, Key, Nonce};
    let data = std::fs::read(dir.join(archive_file_name(entry_key))).ok()?;
    if data.len() < 12 { return None; }
    let cipher = ChaCha20Poly1305::new(Key::from_slice(key));
    cipher.decrypt(Nonce::from_slice(&data[..12]), &data[12..]).ok()
}

/// Removes every archive file; returns bytes freed. The only deleter.
pub(crate) fn archive_delete_all(dir: &Path) -> u64 {
    remove_all_files(dir)
}

pub(crate) fn remove_all_files(dir: &Path) -> u64 {
    let mut freed = 0u64;
    if let Ok(entries) = std::fs::read_dir(dir) {
        for entry in entries.flatten() {
            if let Ok(meta) = entry.metadata() {
                if meta.is_file() && std::fs::remove_file(entry.path()).is_ok() {
                    freed += meta.len();
                }
            }
        }
    }
    freed
}

/// Archives `len` bytes at `data` (an attachment the user sent) under its own
/// content hash. Returns 0 on success, -1 on failure.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_archive_sent_media(
    handle: *mut BareChatClient,
    data: *const u8,
    len: i32,
) -> i32 {
    let bc = handle_ref!(handle, -1);
    let Some(bytes) = (unsafe { ffi_bytes(data, len) }) else { return -1 };
    let Some(key) = media_archive_key(bc) else { return -1 };
    use sha2::Digest;
    let hash: String = sha2::Sha256::digest(bytes).iter().map(|b| format!("{:02x}", b)).collect();
    match archive_put(&media_archive_dir(bc), &key, &format!("sent:{}", hash), bytes) {
        Ok(()) => 0,
        Err(_) => -1,
    }
}

/// Size of the permanent archive in KiB (the archive is not capped, so bytes
/// would overflow i32 at 2 GiB; KiB reaches 2 TiB).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_media_archive_size(handle: *mut BareChatClient) -> i32 {
    if handle.is_null() { return 0; }
    let bc = handle_ref!(handle, -1);
    (media_cache_total_size(&media_archive_dir(bc)) / 1024).min(i32::MAX as u64) as i32
}

/// The explicit owner delete action: removes the whole archive, returns KiB freed.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_delete_media_archive(handle: *mut BareChatClient) -> i32 {
    if handle.is_null() { return 0; }
    let bc = handle_ref!(handle, -1);
    (archive_delete_all(&media_archive_dir(bc)) / 1024).min(i32::MAX as u64) as i32
}

#[cfg(test)]
mod media_archive_tests {
    use super::*;

    fn tmp(name: &str) -> std::path::PathBuf {
        let d = std::env::temp_dir().join(format!("arch_t_{}_{}", name, std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    #[test]
    fn archive_roundtrips_and_is_not_plaintext() {
        let d = tmp("rt");
        let key = [7u8; 32];
        let plain = b"original bytes with EXIF".to_vec();
        archive_put(&d, &key, "mxc://x/y", &plain).unwrap();
        assert_eq!(archive_get(&d, &key, "mxc://x/y").unwrap(), plain);
        assert!(archive_get(&d, &[8u8; 32], "mxc://x/y").is_none());
        let raw = std::fs::read(d.join(archive_file_name("mxc://x/y"))).unwrap();
        assert!(!raw.windows(plain.len()).any(|w| w == &plain[..]));
    }

    #[test]
    fn archive_survives_cache_eviction_purge_and_clear() {
        let base = tmp("surv");
        let cache = base.join("media_cache");
        let arch = base.join("media_archive");
        std::fs::create_dir_all(&cache).unwrap();
        let key = [1u8; 32];
        archive_put(&arch, &key, "mxc://a/b", &vec![5u8; 4096]).unwrap();
        for n in 0..3 { std::fs::write(cache.join(format!("c{n}")), vec![0u8; 4096]).unwrap(); }
        let before = media_cache_total_size(&arch);
        assert!(before > 0);

        enforce_media_cache_cap(&cache, 0);
        assert_eq!(media_cache_total_size(&cache), 0, "cache eviction ran");
        assert_eq!(media_cache_total_size(&arch), before);

        std::fs::write(cache.join("c9"), vec![0u8; 10]).unwrap();
        // startup purge: age 1s + size cap
        std::thread::sleep(std::time::Duration::from_millis(1100));
        assert_eq!(prune_media_cache_dir(&cache, 1, 0), 1, "purge ran");
        assert_eq!(media_cache_total_size(&arch), before);

        std::fs::write(cache.join("c8"), vec![0u8; 10]).unwrap();
        assert_eq!(remove_all_files(&cache), 10, "clear ran");
        assert_eq!(archive_get(&arch, &key, "mxc://a/b").unwrap().len(), 4096);

        assert!(archive_delete_all(&arch) > 0);
        assert!(archive_get(&arch, &key, "mxc://a/b").is_none());
    }
}


#[cfg(test)]
mod media_cache_cap_tests {
    use super::{enforce_media_cache_cap, media_cache_total_size};
    use std::fs;
    use std::time::{Duration, SystemTime};

    /// Creates `name` under `dir` with `len` bytes, backdated by `age_secs`
    /// so eviction order (oldest-first) is deterministic regardless of how
    /// fast the filesystem's mtime clock ticks between writes.
    fn write_aged_file(dir: &std::path::Path, name: &str, len: usize, age_secs: u64) {
        let path = dir.join(name);
        fs::write(&path, vec![0u8; len]).unwrap();
        let mtime = SystemTime::now() - Duration::from_secs(age_secs);
        let file = fs::File::open(&path).unwrap();
        file.set_modified(mtime).unwrap();
    }

    #[test]
    fn under_cap_evicts_nothing() {
        let dir = std::env::temp_dir().join(format!("bc_media_cache_test_{}", line!()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();

        write_aged_file(&dir, "a", 100, 30);
        write_aged_file(&dir, "b", 100, 10);
        enforce_media_cache_cap(&dir, 1_000);

        assert_eq!(media_cache_total_size(&dir), 200);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn over_cap_evicts_oldest_first_until_under() {
        let dir = std::env::temp_dir().join(format!("bc_media_cache_test_{}", line!()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();

        // Oldest ("a") should go first, then ("b"), leaving only the
        // newest ("c") once the cap forces eviction down to <= 120 bytes.
        write_aged_file(&dir, "a", 100, 300);
        write_aged_file(&dir, "b", 100, 200);
        write_aged_file(&dir, "c", 100, 10);
        assert_eq!(media_cache_total_size(&dir), 300);

        enforce_media_cache_cap(&dir, 120);

        assert!(!dir.join("a").exists(), "oldest file should have been evicted first");
        assert!(!dir.join("b").exists(), "second-oldest file should also be evicted to get under cap");
        assert!(dir.join("c").exists(), "newest file should survive eviction");
        assert_eq!(media_cache_total_size(&dir), 100);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn empty_or_missing_dir_is_zero_and_never_panics() {
        let dir = std::env::temp_dir().join("bc_media_cache_test_does_not_exist_xyz");
        let _ = fs::remove_dir_all(&dir);
        assert_eq!(media_cache_total_size(&dir), 0);
        // Must not panic even though the directory was never created.
        enforce_media_cache_cap(&dir, 1_000);
    }
}

#[cfg(test)]
mod media_download_tests {
    use super::{media_download_request_from_json, media_mxc_from_url};

    // REQ-MEDIA-039/041: media is fetched through the core's authenticated
    // Matrix client, so the shell hands it the media and the destination and
    // the core reads the rest. These pin that request shape.
    #[test]
    fn req_media_039_download_request_reads_mxc_and_dest() {
        let (mxc, dest) = media_download_request_from_json(
            r#"{"mxc":"mxc://matrix.org/abc123","dest":"/tmp/bc/out.png"}"#,
        )
        .unwrap();
        assert_eq!(mxc, "mxc://matrix.org/abc123");
        assert_eq!(dest, "/tmp/bc/out.png");
    }

    #[test]
    fn req_media_039_download_request_turns_a_media_url_into_its_mxc() {
        let (mxc, _) = media_download_request_from_json(
            r#"{"url":"https://hs.example/_matrix/client/v1/media/download/matrix.org/abc123","dest":"/tmp/o"}"#,
        )
        .unwrap();
        assert_eq!(mxc, "mxc://matrix.org/abc123");
        // The legacy and thumbnail shapes point at the same media.
        assert_eq!(
            media_mxc_from_url("https://hs.example/_matrix/media/v3/download/matrix.org/abc123").unwrap(),
            "mxc://matrix.org/abc123"
        );
        assert_eq!(
            media_mxc_from_url("https://hs.example/_matrix/client/v1/media/thumbnail/matrix.org/abc123?width=32").unwrap(),
            "mxc://matrix.org/abc123"
        );
        assert_eq!(media_mxc_from_url("mxc://x/y").unwrap(), "mxc://x/y");
    }

    #[test]
    fn req_media_039_download_request_rejects_bad_bodies() {
        assert!(media_download_request_from_json("[]").is_err());
        assert!(media_download_request_from_json("not json").is_err());
        assert!(media_download_request_from_json(r#"{"mxc":"mxc://x/y"}"#).is_err());
        assert!(media_download_request_from_json(r#"{"dest":"/tmp/o"}"#).is_err());
        assert!(media_download_request_from_json(
            r#"{"url":"https://example.com/not-matrix","dest":"/tmp/o"}"#
        )
        .is_err());
        assert!(media_mxc_from_url("https://example.com/foo").is_err());
    }
}

#[cfg(test)]
mod media_file_tests {
    use super::{sanitize_cache_key, write_whole};

    // The working copy of a send still on the device is named after its local
    // address: it must never come out as a runnable name.
    #[test]
    fn a_working_copy_name_has_no_extension() {
        for url in ["mxc://s/x.exe", "mxc://a.b/../c.desktop", "local:/p/q.bat"] {
            assert!(!sanitize_cache_key(url).contains(['.', '/', '\\']), "{url}");
        }
    }

    #[cfg(unix)]
    #[test]
    fn a_written_file_is_the_owners_alone() {
        use std::os::unix::fs::PermissionsExt;
        let dir = std::env::temp_dir().join(format!("private_t_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let p = dir.join("f");
        std::fs::write(&p, b"old").unwrap();
        std::fs::set_permissions(&p, std::fs::Permissions::from_mode(0o644)).unwrap();
        write_whole(&p, b"new").unwrap();
        assert_eq!(std::fs::read(&p).unwrap(), b"new");
        assert_eq!(std::fs::metadata(&p).unwrap().permissions().mode() & 0o777, 0o600);
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
