// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// The router location of a room: `/bc/rooms/<id>` with the room id
/// percent-encoded as one path segment, plus an optional [suffix] such as
/// `/settings`, `/members`, `/media`, `/call`, `/call?video=true` or
/// `?event=<id>` (appended verbatim, so it must carry its own leading `/` or `?`).
///
/// Room ids contain `!` and `:` and may contain `/`, `#` or `?`; unencoded,
/// those split the path or start a fragment/query and the router hands the
/// route a different room id. Every in-app navigation to a room goes through
/// here so the encoding lives in one place.
String roomLocation(String roomId, {String suffix = ''}) =>
    '/bc/rooms/${Uri.encodeComponent(roomId)}$suffix';
