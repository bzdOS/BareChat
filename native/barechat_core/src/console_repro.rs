// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Hidden `bc_console repro-send` / `repro-send-media` subcommands: the
//! helpers for the REQ-CHAT-064/065 regression tests (`tests_send_repro`),
//! formerly the separate programs `repro_send` and `repro_send_media`. The
//! crate builds one executable, so they live here.
//!
//! Their entire job is to run `barechat_init` + `barechat_send_message` /
//! `barechat_send_media` -- the exact production FFI entry points the Dart
//! layer calls -- in a SEPARATE OS process, so the parent test can SIGKILL it
//! and prove (or disprove) that the send survives real process death. Killing
//! a future in-process would leave the crate's tokio runtime, in-memory state
//! and any not-yet-durable data intact; it cannot stand in for "the user's
//! phone died mid-send".
//!
//! Usage:
//!   bc_console repro-send <db_path> <room_id> <body>
//!   bc_console repro-send-media <db_path> <room_id> <marker>
//!
//! Protocol with the parent test: prints exactly one line, `SENDING`, flushed,
//! immediately before the FFI send call; the parent waits for that line and
//! kills the process a measured, short time later (mirroring the live audit's
//! ~20ms window). Left to run to completion it also prints `RESULT:<json>`.
//! `repro-send-media` sends a small fixed non-empty PNG-shaped payload as an
//! `m.image` attachment with the marker as both filename and caption (body).
//!
//! These must be called from a plain (non-async) context: `barechat_init`
//! builds its own tokio runtime.

use std::ffi::{CStr, CString};
use std::io::Write;

/// A tiny, genuinely non-empty payload — real bytes that must reach the
/// server's media repo and the client's local SqliteMediaStore cache, not an
/// empty/degenerate case. Doesn't need to be a valid decodable PNG; only
/// `barechat_send_media`'s own mime-type-driven msgtype selection
/// (`image/png` -> `m.image`) and the durability of these exact bytes are
/// under test here.
pub const MEDIA_PAYLOAD: &[u8] = b"\x89PNG\r\n\x1a\n-not-a-real-png-but-real-bytes-for-repro_send_media-";

/// purpose: `bc_console repro-send <db_path> <room_id> <body>`; args[0] is the subcommand.
pub fn repro_send(args: &[String]) -> i32 {
    if args.len() != 4 {
        eprintln!("usage: bc_console repro-send <db_path> <room_id> <body>");
        return 2;
    }
    let db_path = &args[1];
    let room_id = &args[2];
    let body = &args[3];

    let db_c = CString::new(db_path.as_str()).expect("db_path has no NUL");
    let handle = crate::barechat_init(db_c.as_ptr(), std::ptr::null());
    if handle.is_null() {
        eprintln!("barechat_init returned null");
        return 1;
    }

    let room_c = CString::new(room_id.as_str()).expect("room_id has no NUL");
    let json = serde_json::json!({"msgtype": "m.text", "body": body}).to_string();
    let json_c = CString::new(json).expect("body has no NUL");

    // Flushed BEFORE the call: the parent's kill timer starts from seeing
    // this line, not from process spawn (which would also count homeserver
    // discovery / client build time the live audit's ~20ms window never
    // included).
    println!("SENDING");
    std::io::stdout().flush().expect("flush stdout");

    let ptr = crate::barechat_send_message(handle, room_c.as_ptr(), json_c.as_ptr());
    let result = unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string();
    println!("RESULT:{result}");
    std::io::stdout().flush().expect("flush stdout");
    0
}

/// purpose: `bc_console repro-send-media <db_path> <room_id> <marker>`; args[0] is the subcommand.
pub fn repro_send_media(args: &[String]) -> i32 {
    if args.len() != 4 {
        eprintln!("usage: bc_console repro-send-media <db_path> <room_id> <marker>");
        return 2;
    }
    let db_path = &args[1];
    let room_id = &args[2];
    let marker = &args[3];

    let db_c = CString::new(db_path.as_str()).expect("db_path has no NUL");
    let handle = crate::barechat_init(db_c.as_ptr(), std::ptr::null());
    if handle.is_null() {
        eprintln!("barechat_init returned null");
        return 1;
    }

    let room_c = CString::new(room_id.as_str()).expect("room_id has no NUL");
    let mime_c = CString::new("image/png").unwrap();
    let filename_c = CString::new(format!("{marker}.png")).unwrap();
    // Used as the caption, which becomes the message `body` — the parent
    // test looks this marker up via room.messages()'s plain `content.body`,
    // exactly like the `repro-send` text-message test does.
    let caption_c = CString::new(marker.as_str()).expect("marker has no NUL");
    let empty_c = CString::new("").unwrap();
    let info_c = CString::new("{}").unwrap();

    println!("SENDING");
    std::io::stdout().flush().expect("flush stdout");

    let ptr = crate::barechat_send_media(
        handle,
        room_c.as_ptr(),
        MEDIA_PAYLOAD.as_ptr(),
        MEDIA_PAYLOAD.len() as i32,
        mime_c.as_ptr(),
        filename_c.as_ptr(),
        caption_c.as_ptr(),
        empty_c.as_ptr(), // reply_event_id: none
        info_c.as_ptr(),  // info_json: no extra metadata
        std::ptr::null(), // thumb_data: none
        0,                // thumb_len
        empty_c.as_ptr(), // thumb_mime
    );
    let result = unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string();
    println!("RESULT:{result}");
    std::io::stdout().flush().expect("flush stdout");
    0
}

/// purpose: path of the `bc_console` executable for tests that spawn it
/// (`repro-send*` helpers, console device-id check). Prefers
/// `CARGO_BIN_EXE_bc_console`, else `target/<profile>/bc_console` beside the
/// test binary. `cargo test --lib` does not build the bin, so it fails loudly
/// when it is missing instead of with an opaque spawn error.
#[cfg(test)]
pub(crate) fn bc_console_bin() -> std::path::PathBuf {
    if let Ok(p) = std::env::var("CARGO_BIN_EXE_bc_console") {
        return std::path::PathBuf::from(p);
    }
    let mut exe = std::env::current_exe().expect("current_exe");
    exe.pop(); // .../target/debug/deps
    if exe.ends_with("deps") {
        exe.pop(); // .../target/debug
    }
    exe.push("bc_console");
    assert!(exe.exists(), "{} is missing: run `cargo build --bin bc_console` before the tests that spawn it", exe.display());
    exe
}
