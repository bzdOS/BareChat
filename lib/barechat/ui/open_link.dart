// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// MODULE: open_link
// PURPOSE: what the app shows for a link that named a room or a user: the
//   chat, the user's profile, or a sentence saying why neither. Opening a link
//   joins nothing and sends nothing: a chat with a user is made only by the
//   button of the profile.
// END_AI_HEADER

import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/features/deep_links.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/room_location.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

/// How long an alias waits for the first rooms of a starting app.
const Duration _roomsArrive = Duration(seconds: 10);

/// Opens [id], a `!` room, a `#` alias or an `@` user, on [router].
Future<void> openLinkTarget(GoRouter router, String id, String? eventId) async {
  // bound to the account the link was followed under
  final backend = BareChatBackend.screen();
  var room = id;
  if (id.startsWith('#')) {
    if (backend.rooms.isEmpty) {
      try {
        await backend.onSync.first.timeout(_roomsArrive);
      } on TimeoutException {
        // said below
      }
    }
    final known = backend.rooms.where((r) => r.canonicalAlias == id);
    if (known.isEmpty) {
      _say(router, (l10n) => l10n.chatViewRoomUnavailable);
      return;
    }
    room = known.first.id;
  }
  if (room.startsWith('@')) {
    await _showProfile(router, backend, room);
    return;
  }
  router.go(
    roomLocation(
      room,
      suffix: eventId == null
          ? ''
          : '?event=${Uri.encodeQueryComponent(eventId)}',
    ),
  );
}

/// Follows a link tapped inside the app: opens what it names, or says that it
/// was not understood.
void followLink(GoRouter router, Uri uri) {
  final target = targetFromUri(uri);
  if (target == null) {
    sayLinkUnknown(router);
  } else {
    unawaited(openLinkTarget(router, target.roomId, target.eventId));
  }
}

/// Says that a link was not understood.
void sayLinkUnknown(GoRouter router) =>
    _say(router, (l10n) => l10n.linkNotUnderstood);

void _say(GoRouter router, String Function(L10n l10n) text) {
  final context = router.routerDelegate.navigatorKey.currentContext;
  if (context == null) return;
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
    SnackBar(
      content: Semantics(
        identifier: DialogIds.linkAnswer,
        child: Text(text(L10n.of(context))),
      ),
    ),
  );
}

Future<void> _showProfile(
  GoRouter router,
  BareChatBackend backend,
  String userId,
) async {
  final context = router.routerDelegate.navigatorKey.currentContext;
  if (context == null) return;
  final message = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: SelectableText(userId),
      actions: [
        Semantics(
          identifier: DialogIds.cancel,
          child: TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(L10n.of(dialog).cancel),
          ),
        ),
        Semantics(
          identifier: DialogIds.linkUserMessage,
          child: FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(L10n.of(dialog).chatViewDirectMessage),
          ),
        ),
      ],
    ),
  );
  if (message != true) return;
  try {
    final room = await backend.createRoom(isDm: true, inviteUserIds: [userId]);
    if (room != null) router.go(roomLocation(room));
  } catch (e) {
    debugPrint('openLinkTarget: no chat made: $e');
    _say(router, (l10n) => l10n.chatViewLabelFailedToOpenPrivateChat);
  }
}
