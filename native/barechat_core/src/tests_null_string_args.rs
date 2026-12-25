// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A NULL string argument to any exported call must come back as an error
// (return code or error JSON, plus a recorded message), never a crash.
// Dart passed `nullptr` as the redact reason and the Rust side dereferenced
// it with CStr::from_ptr. Each case runs in a child process so that a
// SIGSEGV in one call is reported against that call, not the whole table.

use std::ffi::CStr;
use std::os::raw::c_char;
use std::process::Command;
use std::ptr;

use crate::*;

enum Ret {
    Int,
    Json,
}
use Ret::*;

impl Ret {
    fn check<T: Into<RetVal>>(&self, h: *mut BareChatClient, v: T, has_handle: bool) -> Result<(), String> {
        let _ = (h, has_handle);
        match (self, v.into()) {
            (Int, RetVal::Int(-1)) => {
                if has_handle {
                    let e = take(barechat_last_error(h));
                    if !e.to_lowercase().contains("null") {
                        return Err(format!("recorded error does not mention null: {e:?}"));
                    }
                }
                Ok(())
            }
            (Int, RetVal::Int(n)) => Err(format!("returned {n}, expected -1")),
            (Json, RetVal::Ptr(p)) => {
                if p.is_null() {
                    return Err("returned NULL".into());
                }
                let s = take(p);
                if s.contains("\"error\"") && s.to_lowercase().contains("null") {
                    Ok(())
                } else {
                    Err(format!("not a null-argument error: {s}"))
                }
            }
            _ => Err("return kind mismatch".into()),
        }
    }
}

enum RetVal {
    Int(i32),
    Ptr(*mut c_char),
}
impl From<i32> for RetVal {
    fn from(v: i32) -> Self { RetVal::Int(v) }
}
impl From<*mut c_char> for RetVal {
    fn from(v: *mut c_char) -> Self { RetVal::Ptr(v) }
}

fn take(p: *mut c_char) -> String {
    let s = unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned();
    barechat_free_string(p);
    s
}

type Case = (&'static str, fn(*mut BareChatClient, &[u8; 4]) -> Result<(), String>);

fn cases() -> Vec<Case> {
    vec![
    ("barechat_login", |h, buf| Int.check(h, unsafe { barechat_login(h, ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_register", |h, buf| Int.check(h, unsafe { barechat_register(h, ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_register_with_auth", |h, buf| Int.check(h, unsafe { barechat_register_with_auth(h, ptr::null(), ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_change_password", |h, buf| Int.check(h, unsafe { barechat_change_password(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_deactivate_account", |h, buf| Int.check(h, unsafe { barechat_deactivate_account(h, ptr::null()) }, true)),
    ("barechat_deactivate_account_with_auth", |h, buf| Int.check(h, unsafe { barechat_deactivate_account_with_auth(h, ptr::null()) }, true)),
    ("barechat_set_display_name", |h, buf| Int.check(h, unsafe { barechat_set_display_name(h, ptr::null()) }, true)),
    ("barechat_set_own_avatar", |h, buf| Int.check(h, unsafe { barechat_set_own_avatar(h, ptr::null()) }, true)),
    ("barechat_set_profile_field", |h, buf| Int.check(h, unsafe { barechat_set_profile_field(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_get_profile_field", |h, buf| Json.check(h, unsafe { barechat_get_profile_field(h, ptr::null()) }, true)),
    ("barechat_delete_profile_field", |h, buf| Int.check(h, unsafe { barechat_delete_profile_field(h, ptr::null()) }, true)),
    ("barechat_get_devices", |h, buf| Json.check(h, unsafe { barechat_get_devices(h, ptr::null()) }, true)),
    ("barechat_verify_device", |h, buf| Int.check(h, unsafe { barechat_verify_device(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_bootstrap_cross_signing_with_password", |h, buf| Int.check(h, unsafe { barechat_bootstrap_cross_signing_with_password(h, ptr::null()) }, true)),
    ("barechat_verification_start", |h, buf| Int.check(h, unsafe { barechat_verification_start(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_verification_accept", |h, buf| Int.check(h, unsafe { barechat_verification_accept(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_job_poll", |h, buf| Json.check(h, unsafe { barechat_job_poll(h, ptr::null()) }, true)),
    ("barechat_get_room", |h, buf| Json.check(h, unsafe { barechat_get_room(h, ptr::null()) }, true)),
    ("barechat_set_room_avatar", |h, buf| Int.check(h, unsafe { barechat_set_room_avatar(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_search_user_directory", |h, buf| Int.check(h, unsafe { barechat_search_user_directory(h, ptr::null(), 0, ptr::null()) }, true)),
    ("barechat_get_members", |h, buf| Json.check(h, unsafe { barechat_get_members(h, ptr::null()) }, true)),
    ("barechat_get_messages", |h, buf| Int.check(h, unsafe { barechat_get_messages(h, ptr::null(), ptr::null(), 0) }, true)),
    ("barechat_get_messages_start", |h, buf| Int.check(h, unsafe { barechat_get_messages_start(h, ptr::null(), ptr::null(), 0, ptr::null()) }, true)),
    ("barechat_get_cached_messages", |h, buf| Int.check(h, unsafe { barechat_get_cached_messages(h, ptr::null(), 0, ptr::null()) }, true)),
    ("barechat_clear_message_cache", |h, buf| Int.check(h, unsafe { barechat_clear_message_cache(h, ptr::null()) }, true)),
    ("barechat_send_message", |h, buf| Json.check(h, unsafe { barechat_send_message(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_send_message_start", |h, buf| Int.check(h, unsafe { barechat_send_message_start(h, ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_get_pending_sends", |h, buf| Json.check(h, unsafe { barechat_get_pending_sends(h, ptr::null()) }, true)),
    ("barechat_retry_pending_send", |h, buf| Json.check(h, unsafe { barechat_retry_pending_send(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_send_media", |h, buf| Json.check(h, unsafe { barechat_send_media(h, ptr::null(), buf.as_ptr(), 0, ptr::null(), ptr::null(), ptr::null(), ptr::null(), ptr::null(), buf.as_ptr(), 0, ptr::null()) }, true)),
    ("barechat_send_call_event", |h, buf| Json.check(h, unsafe { barechat_send_call_event(h, ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_send_reaction", |h, buf| Int.check(h, unsafe { barechat_send_reaction(h, ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_send_reaction_start", |h, buf| Int.check(h, unsafe { barechat_send_reaction_start(h, ptr::null(), ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_send_edit", |h, buf| Json.check(h, unsafe { barechat_send_edit(h, ptr::null(), ptr::null(), ptr::null(), ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_send_reply", |h, buf| Json.check(h, unsafe { barechat_send_reply(h, ptr::null(), ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_send_edit_start", |h, buf| Int.check(h, unsafe { barechat_send_edit_start(h, ptr::null(), ptr::null(), ptr::null(), ptr::null(), ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_send_reply_start", |h, buf| Int.check(h, unsafe { barechat_send_reply_start(h, ptr::null(), ptr::null(), ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_join_room", |h, buf| Int.check(h, unsafe { barechat_join_room(h, ptr::null()) }, true)),
    ("barechat_join_room_via", |h, buf| Int.check(h, unsafe { barechat_join_room_via(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_add_space_child", |h, buf| Int.check(h, unsafe { barechat_add_space_child(h, ptr::null(), ptr::null(), 0, ptr::null()) }, true)),
    ("barechat_remove_space_child", |h, buf| Int.check(h, unsafe { barechat_remove_space_child(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_get_space_children", |h, buf| Json.check(h, unsafe { barechat_get_space_children(h, ptr::null()) }, true)),
    ("barechat_upload_media", |h, buf| Int.check(h, unsafe { barechat_upload_media(h, buf.as_ptr(), 0, ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_upload_media_for_room", |h, buf| Int.check(h, unsafe { barechat_upload_media_for_room(h, ptr::null(), buf.as_ptr(), 0, ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_prepare_sticker_media", |h, buf| Int.check(h, unsafe { barechat_prepare_sticker_media(h, ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_decrypt_media", |h, buf| Int.check(h, unsafe { barechat_decrypt_media(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_get_sso_url", |h, buf| Json.check(h, unsafe { barechat_get_sso_url(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_login_with_token", |h, buf| Int.check(h, unsafe { barechat_login_with_token(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_login_with_access_token", |h, buf| Int.check(h, unsafe { barechat_login_with_access_token(h, ptr::null(), ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_discover_homeserver", |h, buf| Int.check(h, unsafe { barechat_discover_homeserver(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_request_password_reset", |h, buf| Int.check(h, unsafe { barechat_request_password_reset(h, ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_resend_password_reset", |h, buf| Int.check(h, unsafe { barechat_resend_password_reset(h, ptr::null(), ptr::null(), ptr::null(), 0, ptr::null()) }, true)),
    ("barechat_confirm_password_reset", |h, buf| Int.check(h, unsafe { barechat_confirm_password_reset(h, ptr::null(), ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_request_registration_token_email", |h, buf| Int.check(h, unsafe { barechat_request_registration_token_email(h, ptr::null(), ptr::null(), 0, ptr::null()) }, true)),
    ("barechat_request_registration_token_msisdn", |h, buf| Int.check(h, unsafe { barechat_request_registration_token_msisdn(h, ptr::null(), ptr::null(), ptr::null(), 0, ptr::null()) }, true)),
    ("barechat_submit_verification_token", |h, buf| Int.check(h, unsafe { barechat_submit_verification_token(h, ptr::null(), ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_recover_backup", |h, buf| Int.check(h, unsafe { barechat_recover_backup(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_delete_device", |h, buf| Int.check(h, unsafe { barechat_delete_device(h, ptr::null()) }, true)),
    ("barechat_delete_device_with_password", |h, buf| Int.check(h, unsafe { barechat_delete_device_with_password(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_rename_device", |h, buf| Int.check(h, unsafe { barechat_rename_device(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_get_state_event", |h, buf| Json.check(h, unsafe { barechat_get_state_event(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_get_room_image_pack", |h, buf| Json.check(h, unsafe { barechat_get_room_image_pack(h, ptr::null()) }, true)),
    ("barechat_send_state_event", |h, buf| Json.check(h, unsafe { barechat_send_state_event(h, ptr::null(), ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_start_location_beacon", |h, buf| Json.check(h, unsafe { barechat_start_location_beacon(h, ptr::null(), ptr::null(), 0) }, true)),
    ("barechat_send_beacon_update", |h, buf| Json.check(h, unsafe { barechat_send_beacon_update(h, ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_stop_location_beacon", |h, buf| Json.check(h, unsafe { barechat_stop_location_beacon(h, ptr::null()) }, true)),
    ("barechat_get_event", |h, buf| Json.check(h, unsafe { barechat_get_event(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_get_receipts", |h, buf| Json.check(h, unsafe { barechat_get_receipts(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_get_presence", |h, buf| Json.check(h, unsafe { barechat_get_presence(h, ptr::null()) }, true)),
    ("barechat_report_content", |h, buf| Int.check(h, unsafe { barechat_report_content(h, ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_knock", |h, buf| Int.check(h, unsafe { barechat_knock(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_ignore_user", |h, buf| Int.check(h, unsafe { barechat_ignore_user(h, ptr::null()) }, true)),
    ("barechat_unignore_user", |h, buf| Int.check(h, unsafe { barechat_unignore_user(h, ptr::null()) }, true)),
    ("barechat_export_session", |h, buf| Json.check(h, unsafe { barechat_export_session(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_import_session", |h, buf| Json.check(h, unsafe { barechat_import_session(ptr::null(), ptr::null(), ptr::null(), ptr::null()) }, false)),
    ("barechat_send_poll_response", |h, buf| Int.check(h, unsafe { barechat_send_poll_response(h, ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_set_user_power_level", |h, buf| Int.check(h, unsafe { barechat_set_user_power_level(h, ptr::null(), ptr::null(), 0) }, true)),
    ("barechat_get_room_notification_mode", |h, buf| Json.check(h, unsafe { barechat_get_room_notification_mode(h, ptr::null()) }, true)),
    ("barechat_set_room_notification_mode", |h, buf| Int.check(h, unsafe { barechat_set_room_notification_mode(h, ptr::null(), 0) }, true)),
    ("barechat_unmute_room", |h, buf| Int.check(h, unsafe { barechat_unmute_room(h, ptr::null(), 0, 0) }, true)),
    ("barechat_set_room_archived", |h, buf| Int.check(h, unsafe { barechat_set_room_archived(h, ptr::null(), 0) }, true)),
    ("barechat_set_room_favourite", |h, buf| Int.check(h, unsafe { barechat_set_room_favourite(h, ptr::null(), 0) }, true)),
    ("barechat_set_room_low_priority", |h, buf| Int.check(h, unsafe { barechat_set_room_low_priority(h, ptr::null(), 0) }, true)),
    ("barechat_search_messages", |h, buf| Json.check(h, unsafe { barechat_search_messages(h, ptr::null(), 0) }, true)),
    ("barechat_search_messages_in", |h, buf| Json.check(h, unsafe { barechat_search_messages_in(h, ptr::null(), ptr::null(), 0) }, true)),
    ("barechat_post_story", |h, buf| Int.check(h, unsafe { barechat_post_story(h, ptr::null(), buf.as_ptr(), 0, ptr::null(), ptr::null(), ptr::null(), ptr::null(), 0.0, 0.0, ptr::null()) }, true)),
    ("barechat_invite_story_viewer", |h, buf| Int.check(h, unsafe { barechat_invite_story_viewer(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_remove_story_viewer", |h, buf| Int.check(h, unsafe { barechat_remove_story_viewer(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_get_story_items", |h, buf| Int.check(h, unsafe { barechat_get_story_items(h, ptr::null(), ptr::null()) }, true)),
    // REQ-ROOM-045: the caller-supplied job slot name is a string argument too.
    ("barechat_ensure_story_room", |h, buf| Int.check(h, unsafe { barechat_ensure_story_room(h, ptr::null()) }, true)),
    ("barechat_list_story_viewers", |h, buf| Int.check(h, unsafe { barechat_list_story_viewers(h, ptr::null()) }, true)),
    ("barechat_story_feed", |h, buf| Int.check(h, unsafe { barechat_story_feed(h, ptr::null()) }, true)),
    ("barechat_create_room", |h, buf| Int.check(h, unsafe { barechat_create_room(h, ptr::null(), ptr::null(), 0, ptr::null(), 0, ptr::null()) }, true)),
    ("barechat_create_space", |h, buf| Int.check(h, unsafe { barechat_create_space(h, ptr::null(), ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_mark_story_seen", |h, buf| Int.check(h, unsafe { barechat_mark_story_seen(h, ptr::null(), ptr::null()) }, true)),
    ("barechat_leave_room", |h, buf| Int.check(h, unsafe { barechat_leave_room(h as *mut std::ffi::c_void, ptr::null()) }, true)),
    ("barechat_set_room_name", |h, buf| Int.check(h, unsafe { barechat_set_room_name(h as *mut std::ffi::c_void, ptr::null(), ptr::null()) }, true)),
    ("barechat_set_room_topic", |h, buf| Int.check(h, unsafe { barechat_set_room_topic(h as *mut std::ffi::c_void, ptr::null(), ptr::null()) }, true)),
    ("barechat_pin_event", |h, buf| Int.check(h, unsafe { barechat_pin_event(h as *mut std::ffi::c_void, ptr::null(), ptr::null()) }, true)),
    ("barechat_unpin_event", |h, buf| Int.check(h, unsafe { barechat_unpin_event(h as *mut std::ffi::c_void, ptr::null(), ptr::null()) }, true)),
    ("barechat_invite_user", |h, buf| Int.check(h, unsafe { barechat_invite_user(h as *mut std::ffi::c_void, ptr::null(), ptr::null()) }, true)),
    ("barechat_kick_user", |h, buf| Int.check(h, unsafe { barechat_kick_user(h as *mut std::ffi::c_void, ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_ban_user", |h, buf| Int.check(h, unsafe { barechat_ban_user(h as *mut std::ffi::c_void, ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_unban_user", |h, buf| Int.check(h, unsafe { barechat_unban_user(h as *mut std::ffi::c_void, ptr::null(), ptr::null()) }, true)),
    ("barechat_redact", |h, buf| Int.check(h, unsafe { barechat_redact(h as *mut std::ffi::c_void, ptr::null(), ptr::null(), ptr::null()) }, true)),
    ("barechat_set_typing", |h, buf| Int.check(h, unsafe { barechat_set_typing(h as *mut std::ffi::c_void, ptr::null(), ptr::null()) }, true)),
    ("barechat_mark_read", |h, buf| Int.check(h, unsafe { barechat_mark_read(h as *mut std::ffi::c_void, ptr::null(), ptr::null()) }, true)),
    ("barechat_delete_story", |h, buf| Int.check(h, unsafe { barechat_delete_story(h as *mut std::ffi::c_void, ptr::null(), ptr::null()) }, true)),
    ("barechat_chat_list_latest_event", |h, buf| Int.check(h, unsafe { barechat_chat_list_latest_event(h, ptr::null(), ptr::null()) }, true)),
    ]
}

#[test]
fn null_string_args_are_errors_not_crashes() {
    let exe = std::env::current_exe().unwrap();
    let mut failed = Vec::new();
    for (name, _) in cases() {
        let out = Command::new(&exe)
            .args(["--exact", concat!(module_path!(), "::child_case").trim_start_matches("barechat_core::"), "--nocapture", "--test-threads=1"])
            .env("NULL_ARG_CASE", name)
            .output()
            .unwrap();
        if !out.status.success() {
            let err = String::from_utf8_lossy(&out.stderr);
            let line = err.lines().find(|l| l.contains("case failed")).unwrap_or("crashed or exited abnormally");
            failed.push(format!("{name}: {:?} {line}", out.status));
        }
    }
    assert!(failed.is_empty(), "{} of {} calls failed:\n{}", failed.len(), cases().len(), failed.join("\n"));
}

#[test]
fn child_case() {
    let Ok(name) = std::env::var("NULL_ARG_CASE") else { return };
    let h = barechat_init(ptr::null(), ptr::null());
    let buf = [0u8; 4];
    let (_, f) = cases().into_iter().find(|(n, _)| *n == name).expect("case");
    if let Err(e) = f(h, &buf) {
        panic!("case failed: {name}: {e}");
    }
}
