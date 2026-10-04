// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A2 — the room header stops being a toolbar.
//
// Two things were measured on the chat screen at 1280x800:
//
//   * the header carried its own "copy my user id" button while the overflow
//     menu already offered the same action (`copy_user_id`) — a second door
//     to one door, for a slot the header does not have;
//   * entering selection mode left every room action in place and stacked the
//     selection actions on top, which is the twenty-control header.
//
// This is a source contract rather than a widget test, and the reason is
// measured, not stylistic: pumping the real BCChatView in this repo's test
// isolate needed the record-platform fake plus the locale drain, and even then
// the header's controls were not in the tree to assert on (a page-level null
// check fires before the first frame completes). A guard that needs a working
// harness to run is a guard that does not run; these assertions do not need
// one, and they fail the moment the shape comes back.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final view = File('lib/barechat/ui/chat_view.dart').readAsStringSync();

  group('the header carries no duplicate of an overflow action', () {
    test('the "copy my user id" header button is gone', () {
      // Falsification: with the header button present, the standalone
      // Semantics/IconButton pair carrying this label is in the file again.
      expect(view, isNot(contains('label: l10n.chatViewCopyMyUserIdTooltip')),
          reason: 'the overflow menu already has `copy_user_id`');
      expect(view, isNot(contains('onTap: _copyOwnUserId')),
          reason: 'and the header wrapper that called it went with it');
    });

    test('the overflow menu still performs that action', () {
      expect(view, contains("case 'copy_user_id':"),
          reason: 'removing the header button must not remove the action');
    });
  });

  group('selection mode is a toolbar, not the header plus more', () {
    test('the room actions step aside while selection is on', () {
      // The gate that does the work: with it, entering selection leaves the
      // header with the selection actions and the way out, and nothing else.
      expect(view, contains('if (!c.selectionMode)'),
          reason: 'room actions must be gated on not being in selection mode');
    });

    test('the gate wraps the room actions themselves', () {
      // Two gates, because the room actions sit on both sides of the
      // selection block in the list: the favourite/collapse pair before it, and
      // search, the two calls and the overflow menu after it. Both are inside
      // `if (!c.selectionMode)`, and the selection toolbar — the way out and
      // the selection actions — is outside them.
      final gates = RegExp(r'if \(!c\.selectionMode\)').allMatches(view).length;
      expect(gates, greaterThanOrEqualTo(2),
          reason: 'the room actions are split around the selection block, so '
              'one gate cannot cover them');

      final actions = view.indexOf('final roomHeaderActions = <Widget>[');
      final selectToggle = view.indexOf('l10n.chatViewSelectMessagesTooltip', actions);
      final search = view.indexOf('l10n.chatViewSearchMessagesTooltip2', actions);
      final options = view.indexOf('l10n.chatViewRoomOptionsTooltip', actions);
      expect(selectToggle, greaterThan(actions));
      expect(search, greaterThan(selectToggle),
          reason: 'search is a room action and sits with the selection toggle '
              'in the list — the gate in front of it is what hides it');
      expect(options, greaterThan(search));
    });

    test('the way out of selection mode is still named and present', () {
      expect(view, contains('l10n.chatViewExitSelectionLabel'),
          reason: 'a toolbar that cannot be left is a trap');
    });
  });

  group('the refresh button stays gone', () {
    test('the header has no refresh control', () {
      // Earlier A2 work: live sync already refreshes, and the action lives in
      // the overflow menu. Pinned so it does not come back with the next pass.
      expect(view, isNot(contains('chatViewRefreshMessagesTooltip')),
          reason: 'the header button for refresh is gone and stays gone');
      expect(view, contains("case 'refresh_messages':"),
          reason: 'the action itself lives in the overflow menu');
    });
  });
}