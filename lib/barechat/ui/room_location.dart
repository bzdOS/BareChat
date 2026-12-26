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

/// What a press inside the app, or the app's own ringing, hands to the call
/// route as `extra`. A location cannot carry it, so no link, intent or other
/// location from outside starts a call.
class CallFromApp {
  /// The call button.
  const CallFromApp.start() : callId = null, video = false;

  /// An `m.call.invite` that rang: the screen answers or declines this call.
  const CallFromApp.incoming({
    required String this.callId,
    required this.video,
  });

  final String? callId;

  /// Of an incoming call; one that is started says it in the location.
  final bool video;
}
