// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_PERMALINK

import 'package:barechat/barechat/features/deep_links.dart';

// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).

/// Build a matrix.to permalink for a room, or (when [eventId] is given) a
/// specific event inside it. REQ-ROOM-012: the room-only form (no event id)
/// is what the composer's `@`-autocomplete inserts when a room/space
/// suggestion is picked (chat_view.dart's `_acceptSuggestion`) — reusing
/// this same permalink convention rather than hand-rolling a second one.
String permalinkFor(String roomId, [String? eventId]) => eventId == null
    ? 'https://matrix.to/#/$roomId'
    : 'https://matrix.to/#/$roomId/$eventId';

/// Parses a matrix.to permalink into its room id and (if present) event
/// id, or null if [url] isn't one. Handles both `matrix.to/#/<roomId>` and
/// `matrix.to/#/<roomId>/<eventId>` — including a trailing `?via=<server>`
/// on the event id, which the permalink spec allows and which is not part
/// of the event id itself (stripped here, same as ruma/other Matrix
/// clients do when resolving one). A top-level, pure function — like
/// [permalinkFor] above — so it's directly unit-testable without a widget;
/// see test/barechat/permalink_test.dart.
({String roomId, String? eventId})? matrixToTarget(String url) {
  final uri = Uri.tryParse(url);
  return uri != null && uri.host == 'matrix.to' && uri.path == '/'
      ? targetFromUri(uri)
      : null;
}

/// REQ-CHAT-039: true exactly when a parsed matrix.to permalink ([parsed],
/// via [matrixToTarget]) names a specific event inside [currentRoomId] — the
/// room already on screen. [BCMessageBubble._openUrl] uses this to decide
/// whether to jump in place (via `onJumpToEvent`, re-armable so the exact
/// same link can be clicked again and still jump) instead of navigating via
/// `context.go()`, which only resets the *initial-open* jump's one-shot
/// state on a real room change — clicking the same permalink a second time
/// while already viewing that room would otherwise silently do nothing.
/// Pulled out as a pure function (unlike the rest of `_openUrl`, which needs
/// a live `BareChatBackend().rooms` membership check first) so this
/// decision is unit-testable without a live backend or room list.
bool permalinkTargetsCurrentRoomEvent(
  ({String roomId, String? eventId}) parsed,
  String currentRoomId,
) => parsed.roomId == currentRoomId && parsed.eventId != null;
