// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! purpose: Whether the chat list shows the in-app "new message" banner
//!   (REQ-PUSH-002) and for which room. Pure data logic: the rows and the time
//!   come in as parameters, nothing reads a server or sleeps. The core keeps the
//!   previous unread counts and the time of the last banner-worthy signal; Dart
//!   only turns the answer into a SnackBar.
//!
//!   Rules: only joined rooms are considered; a room is a candidate when its
//!   unread count grew against the previous count the core saw (a room never
//!   seen before is only recorded, it never fires); a muted room never fires and
//!   never extends the burst, and neither does the room on screen: its message
//!   is being read already; every candidate extends the burst, and the banner
//!   shows only when the list was quiet for [`QUIET_MS`] before the signal. At
//!   most one banner per call, so two rooms that grew in the same update give
//!   one banner (this replaces the old 400 ms debounce timer in Dart).

use super::*;
use crate::client_types::AccountState;
use serde::Deserialize;
use std::collections::HashMap;

/// The list must have been quiet this long before a signal for it to show.
pub(crate) const QUIET_MS: i64 = 4000;

/// One room as the banner decision needs it.
#[derive(Clone, Debug, Default, Deserialize, PartialEq)]
#[serde(default)]
pub(crate) struct BannerRow {
    pub id: String,
    pub membership: String,
    pub is_muted: bool,
    /// The chat the user has open.
    pub on_screen: bool,
    pub notification_count: u32,
}

/// What the core remembers between two calls.
#[derive(Debug, Default)]
pub(crate) struct BannerState {
    counts: HashMap<String, u32>,
    last_signal_ms: Option<i64>,
}

// START_CHAT_LIST_BANNER_DECIDE
/// purpose: Decides whether to show the "new message" banner for this update
///   of the room list, and for which room.
/// input: `state`: what the previous calls left; `rows`: every room of the list
///   (id, membership, is_muted, on_screen, notification_count); `now_ms`: the current time
///   in ms (a parameter, so tests need no sleep).
/// output: the id of the room to show a banner for, or None. At most one.
/// sideEffects: updates `state` (the counts of all joined rooms, the time of the
///   last signal).
// END_CHAT_LIST_BANNER_DECIDE
pub(crate) fn banner_decide(state: &mut BannerState, rows: &[BannerRow], now_ms: i64) -> Option<String> {
    let signal_before = state.last_signal_ms;
    let mut show: Option<String> = None;
    for r in rows {
        if r.membership != "join" {
            continue;
        }
        let prev = state.counts.get(&r.id).copied();
        let grew = matches!(prev, Some(p) if r.notification_count > p) && r.notification_count > 0;
        if grew && !r.is_muted && !r.on_screen {
            let cooling = matches!(signal_before, Some(s) if now_ms - s < QUIET_MS);
            state.last_signal_ms = Some(now_ms);
            if !cooling && show.is_none() {
                show = Some(r.id.clone());
            }
        }
        state.counts.insert(r.id.clone(), r.notification_count);
    }
    show
}

// START_BARECHAT_CHAT_LIST_BANNER
/// purpose: Asks the core whether the in-app "new message" banner shows for
///   this update of the chat list (REQ-PUSH-002). Dart passes the rows it shows
///   and gets back at most one room; it forms the text itself and shows it.
/// input: `rows_json`: JSON array of `{id, membership, is_muted,
///   on_screen, notification_count}`.
/// output: `{"room_id":"!x","kind":"new_message"}` to show a banner, `{}` for
///   none, `{"ok":false,"error":"..."}` for malformed input.
/// sideEffects: updates this account's remembered counts and last-signal time;
///   reads the system clock.
// END_BARECHAT_CHAT_LIST_BANNER
#[unsafe(no_mangle)]
pub extern "C" fn barechat_chat_list_banner(
    handle: *const BareChatClient,
    rows_json: *const c_char,
) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    let rows_s = ffi_core::cstr_arg!(rows_json).to_owned();
    let now_ms = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    to_c_string(&banner_json(&bc.account, &rows_s, now_ms))
}

/// purpose: The JSON answer of [`barechat_chat_list_banner`] for a given clock.
/// input: the account, the rows JSON, `now_ms`.
/// output: see [`barechat_chat_list_banner`].
/// sideEffects: updates the account's banner state.
pub(crate) fn banner_json(account: &AccountState, rows_json: &str, now_ms: i64) -> String {
    let rows: Vec<BannerRow> = match serde_json::from_str(rows_json) {
        Ok(r) => r,
        Err(e) => return serde_json::json!({"ok": false, "error": format!("bad rows: {e}")}).to_string(),
    };
    let mut st = account.chat_banner.lock().unwrap_or_else(|e| e.into_inner());
    match banner_decide(&mut st, &rows, now_ms) {
        Some(id) => serde_json::json!({"room_id": id, "kind": "new_message"}).to_string(),
        None => "{}".to_owned(),
    }
}
