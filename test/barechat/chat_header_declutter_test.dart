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
  final listSource = File('lib/barechat/ui/chat_list.dart').readAsStringSync();

  group('the header carries no duplicate of an overflow action', () {
    test('the "copy my user id" header button is gone', () {
      // Falsification: with the header button present, the standalone
      // Semantics/IconButton pair carrying this label is in the file again.
      expect(
        view,
        isNot(contains('label: l10n.chatViewCopyMyUserIdTooltip')),
        reason: 'the overflow menu already has `copy_user_id`',
      );
      expect(
        view,
        isNot(contains('onTap: _copyOwnUserId')),
        reason: 'and the header wrapper that called it went with it',
      );
    });

    test('the overflow menu still performs that action', () {
      expect(
        view,
        contains("case 'copy_user_id':"),
        reason: 'removing the header button must not remove the action',
      );
    });
  });

  group('selection mode is a toolbar, not the header plus more', () {
    test('the room actions step aside while selection is on', () {
      // The gate that does the work: with it, entering selection leaves the
      // header with the selection actions and the way out, and nothing else.
      expect(
        view,
        contains('if (!c.selectionMode)'),
        reason: 'room actions must be gated on not being in selection mode',
      );
    });

    test('the gate wraps the room actions themselves', () {
      // The gate count used to be two, because the room actions sat on both
      // sides of the selection block and each side needed its own gate. They
      // are interleaved with it now and each action carries its own condition,
      // so the invariant is not a count any more: the room actions must be
      // gated OFF in selection mode, and the selection actions must be gated
      // ON. Counting one gate to be two was a description of the old shape.
      final roomActionsOff = RegExp(
        r'if \(!c\.selectionMode\)',
      ).allMatches(view).length;
      final selectionActionsOn = RegExp(
        r'if \(c\.selectionMode\)',
      ).allMatches(view).length;
      expect(
        roomActionsOff,
        greaterThanOrEqualTo(1),
        reason: 'room actions must be gated on not being in selection mode',
      );
      expect(
        selectionActionsOn,
        greaterThanOrEqualTo(1),
        reason: 'and the selection toolbar must be gated on being in it',
      );

      // The header has no "Select messages" button any more: entering
      // selection is offered by the overflow menu, which is where that string
      // lives now. So ordering the room actions against a header toggle only
      // described the old layout. What the header still owes is that the room
      // actions sit BEHIND the gate, because the gate is what hides them.
      final actions = view.indexOf('final roomHeaderActions = <Widget>[');
      final gate = view.indexOf('if (!c.selectionMode)', actions);
      final search = view.indexOf(
        'l10n.chatViewSearchMessagesTooltip2',
        actions,
      );
      final options = view.indexOf('l10n.chatViewRoomOptionsTooltip', actions);
      expect(
        gate,
        greaterThan(actions),
        reason: 'the gate has to be inside the actions list to gate it',
      );
      expect(
        search,
        greaterThan(gate),
        reason:
            'search is a room action and sits behind the gate that '
            'hides it',
      );
      expect(options, greaterThan(search));
      expect(
        view,
        contains("value: 'select_messages'"),
        reason: 'the way into selection mode lives in the overflow menu',
      );
    });

    test('the way out of selection mode is still named and present', () {
      // The way out no longer wears an "Exit selection" label — that string is
      // not in this file at all. It is Escape, handled right here, which is why
      // the assertion follows the mechanism instead of the wording: what must
      // not exist is a selection mode with no way out of it.
      expect(
        view,
        contains('c.exitSelection()'),
        reason: 'a selection mode that cannot be left is a trap',
      );
    });
  });

  group('the refresh action is gone entirely', () {
    test(
      'the header has no refresh control and the menu has no refresh row',
      () {
        // A2 verdict: live sync already refreshes, so the action is removed
        // from both the header and the overflow menu — not moved. Pinned so it
        // does not come back with the next pass.
        expect(
          view,
          isNot(contains('chatViewRefreshMessagesTooltip')),
          reason: 'the header button for refresh is gone and stays gone',
        );
        expect(
          view,
          isNot(contains("case 'refresh_messages':")),
          reason: 'the overflow menu must not resurrect the refresh action',
        );
        expect(
          view,
          isNot(contains('chatViewRefreshMessagesLabel')),
          reason: 'no menu row may offer refresh either',
        );
      },
    );
  });

  group('the refresh action is gone from the chat list entirely', () {
    test('the chat list carries no refresh control (live sync covers it)', () {
      // A2 verdict: live sync already refreshes, so the action is removed from
      // the room-list footer toolbar — not moved, not restyled, gone. Pinned so
      // it does not come back with the next pass.
      expect(
        listSource,
        isNot(contains('chatListRefreshTooltip')),
        reason: 'the chat list refresh button is gone',
      );
      expect(
        listSource,
        isNot(contains('Icons.refresh')),
        reason: 'no refresh icon remains in the chat list footer',
      );
    });
  });
}
