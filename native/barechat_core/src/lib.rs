#![recursion_limit = "512"]
// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use std::ffi::CString;
use std::os::raw::c_char;
use std::collections::HashMap;
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc, Mutex,
};
use std::time::Duration;

use ffi_core::{cstr, err_json, ok_json, to_c_string};
use ffi_core::FfiContext;

/// A null `handle` from the caller (Dart holds a null handle between a
/// backend being created and its init finishing) must answer with the
/// export's error value instead of dereferencing it.
macro_rules! handle_ref {
    ($h:expr, $ret:expr) => {
        match unsafe { $h.as_ref() } {
            Some(b) => b,
            None => return $ret,
        }
    };
}
macro_rules! handle_mut {
    ($h:expr, $ret:expr) => {
        match unsafe { $h.as_mut() } {
            Some(b) => b,
            None => return $ret,
        }
    };
}
use matrix_sdk::{
    Client, config::SyncSettings, room::{Room, MessagesOptions}, RoomMemberships,
    authentication::matrix::MatrixSession,
    encryption::{EncryptionSettings, BackupDownloadStrategy},
    encryption::verification::{VerificationRequest, SasVerification, Verification, SasState, VerificationRequestState},
    RefreshTokenError, SessionChange,
    send_queue::{RoomSendQueueUpdate, LocalEchoContent},
    // REQ-CHAT-064/065's own recorded gap ("media/voice sends still go
    // through their own upload+send path"): barechat_send_media routes media
    // through the SAME `RoomSendQueue` the text fix uses, via its own
    // `send_attachment` entry point (the vendored matrix-sdk 0.18.0 crate,
    // src/send_queue/upload.rs) instead of the old two-step
    // upload_bytes_for_room + barechat_send_message.
    attachment::{AttachmentConfig, AttachmentInfo, Thumbnail, BaseImageInfo, BaseVideoInfo, BaseAudioInfo, BaseFileInfo},
    room::reply::{Reply as AttachmentReply, EnforceThread},
};
use matrix_sdk_base::latest_event::LatestEventValue;
use matrix_sdk_base::deserialized_responses::RawSyncOrStrippedState;
use std::path::Path;
use ruma::{
    RoomId, ServerName, UserId, EventId, OwnedUserId, MxcUri, OwnedMxcUri,
    RoomOrAliasId, UInt, SessionId, ClientSecret,
    room::RoomType,
    // REQ-MISC-016 (MSC4133): custom/extended profile fields — first-class
    // support in ruma-client-api 0.24 (pulled in transitively by `ruma =
    // "0.16"`) and wrapped by matrix-sdk 0.18's `Account::{set,delete,
    // fetch}_profile_field*` — no raw HTTP fallback needed.
    profile::{ProfileFieldName, ProfileFieldValue},
    api::client::{
        account::{
            register as register_api,
            change_password,
            request_registration_token_via_email,
            request_registration_token_via_msisdn,
            request_password_change_token_via_email,
        },
        message::get_message_events,
        room::create_room,
        uiaa,
    },
    api::Direction,
    events::{
        room::message::{RoomMessageEventContent, MessageType},
        room::join_rules::JoinRule,
        room::EncryptedFile,
        // REQ-MISC-022: updating a member's per-room avatar means rewriting
        // the existing `m.room.member` content (preserving is_direct/reason/
        // join_authorised_via_users_server), not building a fresh content.
        room::member::RoomMemberEventContent,
        SyncStateEvent,
        room::power_levels::UserPowerLevel,
        reaction::ReactionEventContent,
        relation::Annotation,
        // REQ-CHAT-046/REQ-MISC-006: MSC3489 live location beacon
        // (`m.beacon_info` state + `m.beacon` message-like update). Ruma has
        // shipped typed content for these since well before this SDK's
        // ruma-events 0.34 (pulled in transitively via `ruma = "0.16"`) —
        // `barechat_start_location_beacon`/`barechat_send_beacon_update`/
        // `barechat_stop_location_beacon` below use these typed structs via
        // `Room::send_state_event_for_key`/`Room::send` (like
        // `barechat_send_edit`/`barechat_send_reply` already do for typed
        // relations) instead of hand-rolled JSON — see their doc comments
        // for why the actual wire event type is
        // `org.matrix.msc3672.beacon_info`/`org.matrix.msc3672.beacon`, not
        // literally `m.beacon_info`/`m.beacon`.
        beacon::BeaconEventContent,
        beacon_info::BeaconInfoEventContent,
        // REQ-ROOM-030/REQ-FIND-009: a custom, non-spec room tag ("archived")
        // — Matrix only standardizes m.favourite/m.lowpriority/
        // m.server_notice, so this app defines its own the same way it
        // already defines im.barechat.story for stories (see STORY_TYPE
        // below). TagName::from(ARCHIVED_TAG_NAME) resolves to the `_Custom`
        // variant since the string is neither an `m.*` spec tag nor a
        // `u.*` user tag.
        tag::{TagName, TagInfo},
    },
    events::receipt::ReceiptThread,
};
use ruma::api::client::media::{create_content, get_content};
use ruma::events::relation::{Replacement, Reply, InReplyTo};
use ruma::events::room::message::{Relation, RoomMessageEventContentWithoutRelation, TextMessageEventContent, AddMentions};
use ruma::events::Mentions;
use mime::Mime;
use tokio::runtime::Runtime;
// Encrypted-attachment fix: media bytes sent into an encrypted room were
// previously uploaded/downloaded in plaintext — only the message envelope
// itself got E2EE'd via room.send(). matrix-sdk-crypto's own attachment
// primitives (AES-CTR-256, per the spec's "Sending encrypted attachments":
// https://spec.matrix.org/v1.11/client-server-api/#sending-encrypted-attachments)
// encrypt the bytes client-side before upload and decrypt them after
// download, so ciphertext is the only thing that ever touches the media repo.
use matrix_sdk_crypto::{AttachmentEncryptor, AttachmentDecryptor, MediaEncryptionInfo};
use ruma::api::Metadata;
use std::io::{Cursor, Read as IoRead};
// REQ-ROOM-025 (session export/reimport): base64-encodes the
// salt/nonce/ciphertext fields of an exported session file — see
// encrypt_saved_session/decrypt_session_export below.
use base64::prelude::{BASE64_STANDARD, Engine as _};

// The crate is split by subject into the modules below. Every module reaches the
// shared imports and every sibling item through `use super::*`, and this file
// re-exports each module glob so item paths (`crate::name`, `barechat_core::name`)
// are what they were when everything lived in this one file.
// START_APPLE_LINK
// Why: on Apple the core is linked as a static .a, which carries none of the
// `rustc-link-lib` lines of its dependencies. libgit2 needs zlib and iconv, so
// the core names them itself: each directive becomes an LC_LINKER_OPTION load
// command in the object, and the app's linker reads it from the archive.
#[cfg(target_vendor = "apple")]
core::arch::global_asm!(".linker_option \"-lz\"", ".linker_option \"-liconv\"");
// END_APPLE_LINK

mod e2ee_guard;
mod client_types;
mod client_build;
#[cfg(test)]
mod tests_core_inputs;
#[cfg(test)]
mod tests_plain_media;
mod room_json;
mod room_probe;
mod http_observer;
mod logging;
mod log_mask;
mod store;
mod login;
mod error_kinds;
mod list_order;
mod account;
mod crypto_devices;
mod sync_loop;
mod sync_state;
mod room_list;
mod timeline;
mod local_media;
mod media_reconcile;
mod media_send;
mod agent_http;
#[cfg(test)]
mod tests_agent_http;
#[cfg(test)]
mod tests_output_rules;
#[cfg(test)]
mod tests_no_ca_certs;
mod timeline_actions;
mod room_create;
mod room_directory;
mod pushers;
mod media;
mod account_flows;
mod backup;
#[cfg(test)]
mod sync_flusher_tests;
mod devices;
mod state_events;
mod room_events;
pub mod social;
mod session_export;
mod room_settings;
mod search;
mod stories;
mod ffi_util;
#[cfg(test)]
mod tests_e2ee_diag;
#[cfg(test)]
mod tests_story_space;
#[cfg(test)]
mod tests_e2ee_send;
#[cfg(test)]
mod tests_zero_recipient;
#[cfg(test)]
mod tests_send_guard_member;
#[cfg(test)]
mod tests_media_guard;
#[cfg(test)]
mod tests_send_repro;
#[cfg(test)]
mod tests_abort_send;
#[cfg(test)]
mod tests_retry_send;
mod autogen_ffi;
#[cfg(test)]
mod tests_sync_truncation;
mod sync_apply;
mod link_watch;
#[cfg(test)]
mod tests_sync_cut;
mod local_store;
mod unread;
mod chat_list;
#[cfg(test)]
mod tests_chat_list;
#[cfg(test)]
mod tests_chat_list_membership;
#[cfg(test)]
mod tests_chat_list_folders;
#[cfg(test)]
mod tests_chat_list_spaces;
mod timeline_view;
#[cfg(test)]
mod tests_timeline_view;
#[cfg(test)]
mod tests_timeline_tag;
#[cfg(test)]
mod tests_chat_list_feed;
mod chat_list_hydrate;
mod chat_list_banner;
#[cfg(test)]
mod tests_chat_list_banner;
#[cfg(test)]
mod tests_chat_list_hydrate;
mod session_model;
#[cfg(test)]
mod tests_session_model;
#[cfg(test)]
mod tests_session_wiring;
#[cfg(test)]
mod tests_destroy_clone_drop;
#[cfg(test)]
mod tests_destroy_ffi_boundary;
#[cfg(test)]
mod tests_login_device_id;
#[cfg(test)]
mod tests_messages_path_escape;
#[cfg(test)]
mod tests_null_string_args;
#[cfg(test)]
mod tests_outbox_sync_write;
#[cfg(test)]
mod tests_unread_fixture;
mod console_view;
pub mod console_media;
pub mod device_prune;
pub mod hub_catalog;
pub mod hub_node;
pub mod room_prune;
pub mod semantics_ids_g;
#[cfg(test)]
mod tests_device_prune;
#[cfg(test)]
mod tests_hub_catalog;
#[cfg(test)]
mod tests_room_prune;
/// Hidden `bc_console repro-send*` / `racefix ...` subcommand bodies (the crate builds one executable).
#[doc(hidden)]
pub mod console_repro;
#[doc(hidden)]
pub mod console_racefix;
mod outbox;
#[cfg(test)]
mod tests_lifecycle;
#[cfg(test)]
mod tests_misc_a;
mod typing;
#[cfg(test)]
mod tests_misc_b;
#[cfg(test)]
mod tests_sync_state;
#[cfg(test)]
mod tests_sync_single_loop;
#[cfg(test)]
mod tests_member_counts;
#[cfg(test)]
mod tests_room_row_evidence;
#[cfg(test)]
mod tests_cold_start_room_list;
#[cfg(test)]
mod tests_member_count_after_join;
#[cfg(test)]
mod tests_room_open_requests;
#[cfg(test)]
mod tests_console_rooms;
#[cfg(test)]
mod tests_console_media;
#[cfg(test)]
mod tests_console_media_queued;
#[cfg(test)]
mod tests_http_observer;
#[cfg(test)]
mod tests_console_media_queue_position;
mod tests_media_idle_wait;
#[cfg(test)]
mod tests_offline_pending_echo;
#[cfg(test)]
mod tests_join_encryption_state;
#[cfg(test)]
mod tests_join_without_encryption_event;
#[cfg(test)]
mod tests_cancel_send;
#[cfg(test)]
mod tests_room_probe_store;
#[cfg(test)]
mod tests_ui_reads_no_lock_wait;
#[cfg(test)]
mod tests_room_probe_late_join;
#[cfg(test)]
mod tests_room_key_claim_timeout;
#[cfg(test)]
mod tests_multi_account_two_servers;
#[cfg(test)]
mod tests_offline_queue_key_share;
#[cfg(test)]
mod tests_crypto_lock_order;
#[cfg(test)]
mod tests_job_slots;

pub use e2ee_guard::*;
pub use client_types::*;
pub use client_build::*;
pub use room_json::*;
pub use room_probe::*;
pub use logging::*;
pub use store::*;
pub use login::*;
pub(crate) use error_kinds::*;
pub use account::*;
pub use crypto_devices::*;
pub use sync_loop::*;
pub use sync_state::*;
pub use room_list::*;
pub use chat_list_banner::*;
pub use timeline::*;
pub use media_send::*;
pub use agent_http::*;
pub use timeline_actions::*;
pub use room_create::*;
pub use media::*;
pub use account_flows::*;
pub use backup::*;
pub use devices::*;
pub use state_events::*;
pub use room_events::*;
pub use social::*;
pub use session_export::*;
pub use room_settings::*;
pub use search::*;
pub use stories::*;
pub use ffi_util::*;
pub use autogen_ffi::*;
pub use unread::*;
pub use console_view::*;
pub use outbox::*;
pub(crate) use typing::*;
#[cfg(test)]
mod tests_session_export_file;
#[cfg(test)]
mod tests_send_queue_resume;
