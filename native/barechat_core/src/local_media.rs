// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_LOCAL_MEDIA
//! purpose: The bytes of a media send that has not left the device yet, named
//!   so the shell can draw them: a pending-sends entry carries `content` with
//!   `info`, `x_local_media` and `x_local_thumbnail`, and
//!   `barechat_decrypt_media` turns either name into a file. The names are
//!   never put into `url`/`file`, so nothing treats them as server media.
// END_LOCAL_MEDIA

use matrix_sdk::media::{MediaFormat, MediaRequestParameters};
use matrix_sdk::ruma::events::room::MediaSource;
use matrix_sdk::ruma::OwnedMxcUri;
use matrix_sdk::Client;
use serde_json::{json, Value};

/// The send queue's own media: the SDK's local mxc URIs.
const QUEUED: &str = "mxc://send-queue.localhost/";
/// A send that failed before the queue took it (see `outbox::held_media_store`).
const HELD: &str = "mxc://held.localhost/";
const HELD_THUMB: &str = "mxc://held-thumb.localhost/";

/// Whether `url` names bytes on this device rather than on a server.
pub(crate) fn is_local(url: &str) -> bool {
    [QUEUED, HELD, HELD_THUMB].iter().any(|p| url.starts_with(p))
}

/// `content` of a queued media entry, from the queued event's own content.
pub(crate) fn queued_content(event: &Value) -> Value {
    let local = |v: &Value, plain: &str, file: &str| {
        v.get(plain).or_else(|| v.get(file).and_then(|f| f.get("url"))).and_then(Value::as_str)
            .filter(|u| is_local(u)).map(str::to_owned)
    };
    let mut info = event.get("info").cloned().unwrap_or_else(|| json!({}));
    let thumb = local(&info, "thumbnail_url", "thumbnail_file");
    if let Some(o) = info.as_object_mut() {
        o.remove("thumbnail_url");
        o.remove("thumbnail_file");
    }
    json!({"info": info, "x_local_media": local(event, "url", "file"), "x_local_thumbnail": thumb})
}

/// `content` of a held entry, from its outbox row.
pub(crate) fn held_content(row: &Value, txn: &str) -> Value {
    let given = |k: &str| row.get("info").and_then(|i| i.get(k)).cloned().unwrap_or(Value::Null);
    let has_thumb = row.get("has_thumb").and_then(Value::as_bool).unwrap_or(false);
    json!({
        "info": {"w": given("width"), "h": given("height"), "mimetype": row.get("mime")},
        "x_local_media": format!("{HELD}{txn}"),
        "x_local_thumbnail": has_thumb.then(|| format!("{HELD_THUMB}{txn}")),
    })
}

/// The bytes `url` names. `db`, `key` and `room_id` are needed for a held send only.
pub(crate) async fn read(client: &Client, url: &str, db: Option<&str>, key: Option<&[u8; 32]>, room_id: &str) -> Result<Vec<u8>, String> {
    let gone = || "the local file is no longer there".to_string();
    if url.starts_with(QUEUED) {
        let request = MediaRequestParameters {
            source: MediaSource::Plain(OwnedMxcUri::from(url)),
            format: MediaFormat::File,
        };
        return client.media().get_media_content(&request, true).await.map_err(|e| e.to_string());
    }
    let db = db.ok_or_else(gone)?;
    let (txn, thumb) = match url.strip_prefix(HELD) {
        Some(t) => (t, false),
        None => (url.strip_prefix(HELD_THUMB).ok_or_else(gone)?, true),
    };
    // Unreadable now is an error of its own: nothing is concluded from it.
    let held = crate::outbox::held_media_load(db, key, room_id, txn)?.ok_or_else(gone)?;
    if thumb { held.thumb.ok_or_else(gone) } else { Ok(held.data) }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn queued_content_names_local_bytes_and_no_server_fields() {
        let c = queued_content(&json!({
            "url": "mxc://send-queue.localhost/a",
            "info": {"size": 7, "thumbnail_url": "mxc://send-queue.localhost/b"},
        }));
        assert_eq!(c["x_local_media"], "mxc://send-queue.localhost/a");
        assert_eq!(c["x_local_thumbnail"], "mxc://send-queue.localhost/b");
        assert_eq!(c["info"], json!({"size": 7}));
        assert!(c.get("url").is_none() && c.get("file").is_none());
        let server = queued_content(&json!({"url": "mxc://example.org/a"}));
        assert!(server["x_local_media"].is_null());
    }

    #[test]
    fn held_content_names_the_thumbnail_only_when_kept() {
        let row = json!({"mime": "video/mp4", "has_thumb": false, "info": {"width": 4}});
        let c = held_content(&row, "t1");
        assert_eq!(c["x_local_media"], "mxc://held.localhost/t1");
        assert!(c["x_local_thumbnail"].is_null());
        assert_eq!(c["info"]["w"], 4);
    }
}
