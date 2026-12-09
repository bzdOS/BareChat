// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_STORY_REPLY
/// purpose: FC #276 — wire a story viewer's "reply" action to opening (or
///   reusing) a DM with the story's author, with the composer already
///   pointed at the real story event so the reply carries actual context
///   instead of "only refer[ring] to timezone/language on responder time".
/// intent: S2 is building the story viewer (story_viewer.dart) in a
///   parallel worktree; it doesn't exist in this tree yet, so this is the
///   integration point it should call from whatever reply hook it exposes
///   once merged, e.g.:
///     onReply: () => openDmAndReplyToStory(context,
///         authorUserId: storyEvent.senderId!, storyEvent: storyEvent)
///   Deliberately decoupled from the exact hook shape (VoidCallback vs.
///   something richer) so a small signature mismatch at merge time doesn't
///   require rewriting this function — see HANDOFF for the integration
///   note.
// END_STORY_REPLY
import 'package:barechat/barechat/ui/room_location.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

/// Opens (or reuses — [BareChatBackend.createRoom]'s `isDm: true` dedups an
/// existing DM the same way chat_view.dart's own "Reply Privately"
/// (`_replyPrivate`) already relies on) a DM with [authorUserId], then
/// pre-fills that room's composer with a reply pointed at [storyEvent] —
/// the same `ChatController.startReply`/`BCReplyBar` mechanism any normal
/// reply already uses (see `BCChatView.initialReplyTo`, which is how the
/// event gets there across the navigation).
///
/// [createDm] and [navigate] are seams for testing this function's own
/// glue logic (right user invited, right event handed to the right route)
/// without a live Matrix session; production callers should leave both at
/// their defaults.
Future<void> openDmAndReplyToStory(
  BuildContext context, {
  required String authorUserId,
  required BCEvent storyEvent,
  Future<String?> Function(String authorUserId)? createDm,
  void Function(String path, {Object? extra})? navigate,
}) async {
  final create =
      createDm ??
      (uid) => BareChatBackend().createRoom(isDm: true, inviteUserIds: [uid]);
  final go = navigate ?? (path, {extra}) => context.push(path, extra: extra);
  try {
    final dmId = await create(authorUserId);
    if (dmId == null || !context.mounted) return;
    go(
      roomLocation(dmId),
      extra: {'replyTo': storyEvent},
    );
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(friendlyError(e, maybeL10n(context)))));
    }
  }
}
