// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The decisive experiment: two requests, one room id, one test.
//
// `#` starts a URI fragment, so a room id that reaches a request path
// unencoded is cut at the `#` and the server is asked about a room called `!`.
// The device audit saw exactly that for the timeline — `/rooms/!/messages` —
// while the state requests for the SAME room went out correctly percent-encoded.
//
// Both shapes are built by the same macro, so this builds both and prints both
// final paths. If one loses the `#` and the other keeps it, the loss is in the
// macro and belongs upstream. If both keep it, the timeline loses the id
// somewhere in our own call path instead, and no amount of patching a
// dependency will help.
use std::borrow::Cow;
use std::collections::BTreeMap;

use ruma::api::auth_scheme::SendAccessToken;
use ruma::api::{Direction, OutgoingRequest, SupportedVersions};
use ruma::api::OutgoingRequestExt as _;
use ruma::api::OutgoingRequestAppserviceExt;
use ruma::RoomId;
use ruma_client_api::message::get_message_events;
use ruma_client_api::state::get_state_events;

/// A local part may contain `#`, so this is a legal room id.
const ROOM_WITH_HASH: &str = "!a#b:c";

fn versions() -> Cow<'static, SupportedVersions> {
    Cow::Owned(SupportedVersions::from_parts(
        &["v1.4".to_owned()],
        &BTreeMap::new(),
    ))
}

fn room() -> ruma::OwnedRoomId {
    RoomId::parse(ROOM_WITH_HASH)
        .expect("a room id with a hash is a legal id")
        .to_owned()
}

#[test]
fn messages_and_state_paths_for_a_room_id_containing_a_hash() {
    let messages = get_message_events::v3::Request::new(room(), Direction::Backward)
        .try_into_http_request::<Vec<u8>>(
            "http://localhost",
            SendAccessToken::IfRequired("access_token"),
            versions(),
        )
        .expect("the messages request renders");
    let messages_path = messages.uri().path().to_owned();
    println!("MESSAGES path={messages_path}");

    let state = get_state_events::v3::Request::new(room())
        .try_into_http_request::<Vec<u8>>(
            "http://localhost",
            SendAccessToken::IfRequired("access_token"),
            versions(),
        )
        .expect("the state request renders");
    let state_path = state.uri().path().to_owned();
    println!("STATE path={state_path}");

    // Both shapes, both asserted. The measurement settled it: the builder
    // escapes the hash, so this is now a lock on a proven property rather than
    // a printed observation. If a dependency update ever stops escaping, this
    // is what says so — and it says which of the two paths changed.
    for (name, path) in [("messages", &messages_path), ("state", &state_path)] {
        assert!(
            !path.contains('#'),
            "{name}: a bare # in a request path is a fragment delimiter and \
             truncates the room id: {path}"
        );
        assert!(
            path.contains("%23"),
            "{name}: the hash must arrive percent-encoded so the whole id \
             reaches the server: {path}"
        );
        assert!(
            path.contains("!a%23b:c"),
            "{name}: the id must survive whole, local part and server name \
             alike: {path}"
        );
    }
}
