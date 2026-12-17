// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// ──────────────── HTTP pushers (POST /pushers/set) ────────────────

// START_PUSHER_GATEWAY_URL
/// purpose: The Matrix push-gateway URL of a raw UnifiedPush endpoint, per
///   the UnifiedPush project's documented "gateway discovery" convention
///   (https://unifiedpush.org/users/gateway/): a Matrix-spec-shaped push
///   gateway lives on the *same host* as the endpoint itself, at the fixed
///   path `/_matrix/push/v1/notify`. This is NOT the raw endpoint URL (that
///   goes in the pusher's `pushkey` field instead) but a sibling path the
///   distributor's own server exposes to translate the standard Matrix
///   push-gateway protocol into a real UnifiedPush delivery.
///   REQ-PUSH-015: confirmed live against the public ntfy.sh server (GET and
///   POST of that path answer `200` / `{"rejected":[]}`), and the raw
///   endpoint as the pusher's `data.url` was rejected by this project's own
///   Synapse with `400 M_MISSING_PARAM: Config Error: 'url' must have a path
///   of '/_matrix/push/v1/notify'` — i.e. registration could never succeed
///   with the raw endpoint there.
/// input: endpoint: &str — the UnifiedPush endpoint URL.
/// output: the gateway URL as a string (scheme, host and port of the
///   endpoint, path `/_matrix/push/v1/notify`, no query/fragment), or a
///   message when the endpoint is not an absolute URL.
/// sideEffects: none.
// END_PUSHER_GATEWAY_URL
pub(crate) fn pusher_gateway_url_for(endpoint: &str) -> Result<String, String> {
    let mut gateway =
        url::Url::parse(endpoint).map_err(|e| format!("endpoint is not a URL: {e}"))?;
    if gateway.host_str().is_none() {
        return Err(format!("endpoint has no host: {endpoint}"));
    }
    gateway.set_path("/_matrix/push/v1/notify");
    gateway.set_query(None);
    gateway.set_fragment(None);
    Ok(gateway.to_string())
}

// START_PUSHER_REQUEST
/// purpose: The `pushers/set` request from the Dart JSON body, so the shell
///   only says what the user asked and the core owns the Matrix shape.
/// input: request_json:
///   `{"action"?: "post"|"delete", "pushkey", "app_id", ...}`
///   `pushkey` is the raw UnifiedPush endpoint (the gateway URL is derived
///   from it, see [`pusher_gateway_url_for`], unless `gateway_url` is given).
///   For `post` (the default): `app_display_name`, `device_display_name`
///   (both required by the Matrix spec), optional `lang` (default "en"),
///   `append` (default false) and `profile_tag`.
///   For `delete`: only `pushkey` and `app_id`, the pusher's identity.
/// output: the ruma request, or a message naming the field that did not parse.
/// sideEffects: none.
// END_PUSHER_REQUEST
pub(crate) fn pusher_request_from_json(
    request_json: &str,
) -> Result<ruma::api::client::push::set_pusher::v3::Request, String> {
    use ruma::api::client::push::{PusherIds, PusherInit, PusherKind, set_pusher};
    use ruma::push::HttpPusherData;

    let v: serde_json::Value = serde_json::from_str(request_json)
        .map_err(|e| format!("pusher request is not JSON: {e}"))?;
    let obj = v
        .as_object()
        .ok_or("pusher request must be a JSON object".to_string())?;
    let required = |name: &str| -> Result<String, String> {
        obj.get(name)
            .and_then(|s| s.as_str())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_owned)
            .ok_or_else(|| format!("pusher request needs a non-empty {name}"))
    };
    let pushkey = required("pushkey")?;
    let app_id = required("app_id")?;
    match obj.get("action").and_then(|a| a.as_str()).unwrap_or("post") {
        "post" => {
            let app_display_name = required("app_display_name")?;
            let device_display_name = required("device_display_name")?;
            let lang = obj
                .get("lang")
                .and_then(|l| l.as_str())
                .map(str::trim)
                .filter(|l| !l.is_empty())
                .unwrap_or("en")
                .to_owned();
            let gateway_url = match obj
                .get("gateway_url")
                .and_then(|g| g.as_str())
                .map(str::trim)
                .filter(|g| !g.is_empty())
            {
                Some(g) => g.to_owned(),
                None => pusher_gateway_url_for(&pushkey)?,
            };
            let init = PusherInit {
                ids: PusherIds::new(pushkey, app_id),
                kind: PusherKind::Http(HttpPusherData::new(gateway_url)),
                app_display_name,
                device_display_name,
                profile_tag: obj
                    .get("profile_tag")
                    .and_then(|p| p.as_str())
                    .map(str::to_owned),
                lang,
            };
            let mut req = set_pusher::v3::Request::post(init.into());
            if let set_pusher::v3::PusherAction::Post(data) = &mut req.action {
                data.append = obj.get("append").and_then(|a| a.as_bool()).unwrap_or(false);
            }
            Ok(req)
        }
        "delete" => Ok(set_pusher::v3::Request::delete(PusherIds::new(
            pushkey, app_id,
        ))),
        other => Err(format!("pusher action is post or delete, not {other}")),
    }
}

/// purpose: Error JSON of the pusher call that keeps the HTTP status, so the
///   shell can still tell an expired session (401) from a server fault.
fn pusher_error_json(msg: &str, status: Option<u16>) -> *mut c_char {
    to_c_string(&serde_json::json!({"error": msg, "status": status}).to_string())
}

// START_SET_PUSHER
/// purpose: Register, update or delete this session's HTTP pusher through the
///   core's Matrix client (the `pushers/set` endpoint the shell used to call
///   with `package:http`, REQ-PUSH-015). The core's request path owns the
///   access-token refresh, so a token that expired while the process was
///   killed is refreshed and the request retried here exactly as for `/sync`.
/// input: `request_json` as [`pusher_request_from_json`] reads it.
/// output: `{"ok": true}`, or `{"error": "...", "status": <http status or null>}`.
///   The caller frees the string with `barechat_free_string`.
/// sideEffects: one request to the homeserver inside `block_on`.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_set_pusher(
    handle: *mut BareChatClient,
    request_json: *const c_char,
) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    let request_json = ffi_core::cstr_arg!(bc, request_json).to_owned();
    let req = match pusher_request_from_json(&request_json) {
        Ok(r) => r,
        Err(e) => {
            set_err(bc, &e);
            return pusher_error_json(&e, None);
        }
    };
    let client = match client_or_int(bc) {
        Ok(c) => c,
        Err(_) => return err_json("not logged in"),
    };
    match bc.rt.block_on(async { client.send(req).await }) {
        Ok(_) => to_c_string(&serde_json::json!({"ok": true}).to_string()),
        Err(e) => {
            let status = e.as_client_api_error().map(|a| a.status_code.as_u16());
            set_err(bc, &e);
            pusher_error_json(&e.to_string(), status)
        }
    }
}
// END_SET_PUSHER

#[cfg(test)]
mod pusher_tests {
    use super::{pusher_gateway_url_for, pusher_request_from_json};
    use ruma::api::client::push::{PusherKind, set_pusher};

    // REQ-PUSH-015: a message must reach the device as a notification, which
    // needs the pusher registered with the homeserver; these pin the request
    // the core sends for it.
    #[test]
    fn req_push_015_gateway_url_is_the_notify_path_on_the_endpoints_host() {
        assert_eq!(
            pusher_gateway_url_for("https://ntfy.sh/upSM1I8VqhLs7n?up=1").unwrap(),
            "https://ntfy.sh/_matrix/push/v1/notify"
        );
        assert_eq!(
            pusher_gateway_url_for("https://push.example.org:8443/some/topic?up=1&x=y").unwrap(),
            "https://push.example.org:8443/_matrix/push/v1/notify"
        );
        assert_eq!(
            pusher_gateway_url_for("http://push.example.org/topic").unwrap(),
            "http://push.example.org/_matrix/push/v1/notify"
        );
        assert!(pusher_gateway_url_for("not a url").is_err());
    }

    #[test]
    fn req_push_015_post_carries_pushkey_gateway_and_required_fields() {
        let req = pusher_request_from_json(
            r#"{"pushkey":"https://ntfy.sh/topic?up=1","app_id":"io.uniwebs.push","app_display_name":"BareChat","device_display_name":"BareChat"}"#,
        )
        .unwrap();
        match &req.action {
            set_pusher::v3::PusherAction::Post(data) => {
                assert_eq!(data.pusher.ids.pushkey, "https://ntfy.sh/topic?up=1");
                assert_eq!(data.pusher.ids.app_id, "io.uniwebs.push");
                assert_eq!(data.pusher.app_display_name, "BareChat");
                assert_eq!(data.pusher.device_display_name, "BareChat");
                assert_eq!(data.pusher.lang, "en");
                assert!(!data.append);
                match &data.pusher.kind {
                    PusherKind::Http(http) => {
                        assert_eq!(http.url, "https://ntfy.sh/_matrix/push/v1/notify")
                    }
                    _ => panic!("expected an http pusher"),
                }
            }
            _ => panic!("expected a post action"),
        }
    }

    #[test]
    fn req_push_015_post_honours_lang_append_profile_tag_and_explicit_gateway() {
        let req = pusher_request_from_json(
            r#"{"pushkey":"https://ntfy.sh/t","app_id":"a","app_display_name":"A","device_display_name":"D","lang":"de","append":true,"profile_tag":"pt","gateway_url":"https://gw.example/_matrix/push/v1/notify"}"#,
        )
        .unwrap();
        match &req.action {
            set_pusher::v3::PusherAction::Post(data) => {
                assert_eq!(data.pusher.lang, "de");
                assert!(data.append);
                assert_eq!(data.pusher.profile_tag.as_deref(), Some("pt"));
                match &data.pusher.kind {
                    PusherKind::Http(http) => {
                        assert_eq!(http.url, "https://gw.example/_matrix/push/v1/notify")
                    }
                    _ => panic!("expected an http pusher"),
                }
            }
            _ => panic!("expected a post action"),
        }
    }

    #[test]
    fn req_push_015_delete_names_pushkey_and_app_id_only() {
        let req = pusher_request_from_json(
            r#"{"action":"delete","pushkey":"https://ntfy.sh/t","app_id":"a"}"#,
        )
        .unwrap();
        match &req.action {
            set_pusher::v3::PusherAction::Delete(ids) => {
                assert_eq!(ids.pushkey, "https://ntfy.sh/t");
                assert_eq!(ids.app_id, "a");
            }
            _ => panic!("expected a delete action"),
        }
    }

    #[test]
    fn req_push_015_a_bad_body_is_an_error_not_a_panic() {
        assert!(pusher_request_from_json("[]").is_err());
        assert!(pusher_request_from_json("not json").is_err());
        assert!(pusher_request_from_json(r#"{"app_id":"a"}"#).is_err());
        assert!(pusher_request_from_json(
            r#"{"pushkey":"https://ntfy.sh/t","app_id":"a","app_display_name":"A"}"#
        )
        .is_err());
        assert!(pusher_request_from_json(
            r#"{"action":"other","pushkey":"https://ntfy.sh/t","app_id":"a"}"#
        )
        .is_err());
    }
}
