// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// ──────────────── public room directory ────────────────

// START_PUBLIC_ROOMS_REQUEST
/// purpose: The public room directory request from the Dart JSON body, so the
///   shell only says what the user asked and the core owns the Matrix shape.
/// input: request_json: `{"server"?, "limit"?, "since"?, "filter"?: {"generic_search_term"?}}`
///   (the fields the old Dart `POST publicRooms` body carried). `server` may
///   be a bare server name or a URL (`https://matrix.org/`), as the directory
///   screen's server field allowed; it is normalised to its server name.
/// output: the ruma request, or a message naming the field that did not parse.
/// sideEffects: none.
// END_PUBLIC_ROOMS_REQUEST
pub(crate) fn public_rooms_request_from_json(
    request_json: &str,
) -> Result<ruma::api::client::directory::get_public_rooms_filtered::v3::Request, String> {
    use ruma::api::client::directory::get_public_rooms_filtered;
    let v: serde_json::Value = serde_json::from_str(request_json)
        .map_err(|e| format!("public rooms request is not JSON: {e}"))?;
    if !v.is_object() {
        return Err("public rooms request must be a JSON object".to_string());
    }
    let mut req = get_public_rooms_filtered::v3::Request::new();
    if let Some(raw) = v.get("server").and_then(|s| s.as_str()).map(str::trim).filter(|s| !s.is_empty()) {
        let name = raw
            .strip_prefix("https://")
            .or_else(|| raw.strip_prefix("http://"))
            .unwrap_or(raw)
            .trim_end_matches('/');
        req.server = Some(
            ServerName::parse(name)
                .map_err(|_| format!("server is not a Matrix server name: {raw}"))?
                .to_owned(),
        );
    }
    if let Some(limit) = v.get("limit").and_then(|l| l.as_u64()) {
        req.limit = ruma::UInt::new(limit);
    }
    if let Some(since) = v.get("since").and_then(|s| s.as_str()).filter(|s| !s.is_empty()) {
        req.since = Some(since.to_owned());
    }
    if let Some(term) = v
        .get("filter")
        .and_then(|f| f.get("generic_search_term"))
        .and_then(|s| s.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        let mut filter = ruma::directory::Filter::default();
        filter.generic_search_term = Some(term.to_owned());
        req.filter = filter;
    }
    Ok(req)
}

/// purpose: Error JSON of the directory call that keeps the HTTP status, so
///   the shell can still tell "no directory here" (404) from "server broke"
///   exactly as it did when it parsed the raw response itself.
fn public_rooms_error_json(msg: &str, status: Option<u16>) -> *mut c_char {
    to_c_string(
        &serde_json::json!({"error": msg, "status": status}).to_string(),
    )
}

/// purpose: List a page of the public room directory through the core's
///   Matrix client (the `publicRooms` endpoint the shell used to call with
///   `package:http`, REQ-ROOM-023/REQ-FIND-012).
/// input: `request_json` as [`public_rooms_request_from_json`] reads it.
/// output: `{"chunk": [...], "next_batch"?, "prev_batch"?, "total_room_count_estimate"?}`
///   (the endpoint's own fields, chunk entries as the spec serializes them),
///   or `{"error": "...", "status": <http status or null>}`. The caller frees
///   the string with `barechat_free_string`.
/// sideEffects: one request to the homeserver inside `block_on`.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_public_rooms(
    handle: *mut BareChatClient,
    request_json: *const c_char,
) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    let request_json = ffi_core::cstr_arg!(bc, request_json).to_owned();
    let req = match public_rooms_request_from_json(&request_json) {
        Ok(r) => r,
        Err(e) => {
            set_err(bc, &e);
            return public_rooms_error_json(&e, None);
        }
    };
    let client = match client_or_int(bc) {
        Ok(c) => c,
        Err(_) => return err_json("not logged in"),
    };
    let res = bc.rt.block_on(client.public_rooms_filtered(req));
    match res {
        Ok(resp) => to_c_string(
            &serde_json::json!({
                "chunk": resp.chunk,
                "next_batch": resp.next_batch,
                "prev_batch": resp.prev_batch,
                "total_room_count_estimate": resp.total_room_count_estimate,
            })
            .to_string(),
        ),
        Err(e) => {
            let status = e.as_client_api_error().map(|a| a.status_code.as_u16());
            set_err(bc, &e);
            public_rooms_error_json(&e.to_string(), status)
        }
    }
}

#[cfg(test)]
mod public_rooms_tests {
    use super::public_rooms_request_from_json;

    // The dispatch named REQ-ROOM-001, but that ID is space creation and
    // self-reference validation (requirements/map/spaces_rooms.xml:18); the
    // public room directory is REQ-ROOM-023 (join public rooms from the
    // directory) with REQ-FIND-012 for the search filter.
    #[test]
    fn req_room_023_request_json_maps_server_limit_since_and_search_term() {
        let req = public_rooms_request_from_json(
            r#"{"limit":50,"since":"t1-2","server":"matrix.org","filter":{"generic_search_term":"rust"}}"#,
        )
        .unwrap();
        assert_eq!(req.limit, ruma::UInt::new(50));
        assert_eq!(req.since.as_deref(), Some("t1-2"));
        assert_eq!(req.server.as_ref().map(|s| s.as_str()), Some("matrix.org"));
        assert_eq!(req.filter.generic_search_term.as_deref(), Some("rust"));
    }

    #[test]
    fn req_room_023_empty_body_is_the_plain_directory() {
        let req = public_rooms_request_from_json("{}").unwrap();
        assert_eq!(req.limit, None);
        assert_eq!(req.since, None);
        assert_eq!(req.server, None);
        assert_eq!(req.filter.generic_search_term, None);
    }

    #[test]
    fn req_room_023_a_url_server_is_normalised_and_blank_fields_dropped() {
        let req = public_rooms_request_from_json(
            r#"{"server":"https://matrix.org/","since":"","filter":{"generic_search_term":"  "}}"#,
        )
        .unwrap();
        assert_eq!(req.server.as_ref().map(|s| s.as_str()), Some("matrix.org"));
        assert_eq!(req.since, None);
        assert_eq!(req.filter.generic_search_term, None);
    }

    #[test]
    fn req_room_023_a_bad_server_or_body_is_an_error_not_a_panic() {
        assert!(public_rooms_request_from_json(r#"{"server":"not a server"}"#).is_err());
        assert!(public_rooms_request_from_json("[]").is_err());
        assert!(public_rooms_request_from_json("not json").is_err());
    }
}
