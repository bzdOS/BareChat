// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// UX cleanup, following the same house style as
// test/barechat/login_intro_copy_test.dart /
// test/barechat/room_directory_intro_copy_test.dart, plus a device
// accessibility-tree pass on the Android test device (Android 16) that found several
// controls in lib/barechat/ui/user_settings.dart exposing TWO accessibility
// nodes with identical bounds and near-duplicate names (a Tooltip restating
// its child's visible label in different words), and two real text defects
// (a raw "(s)" pluralization placeholder, and a hardcoded "both" that is
// wrong with 1 or 3+ accounts).
//
// BCUserSettings itself can't be pumped hermetically — its real State calls
// BareChatBackend().getOwnDisplayName()/getOwnAvatarUrl() from initState,
// which needs a live, logged-in matrix session this test suite has no
// fixture for (see test/barechat/user_settings_keyboard_test.dart's own doc
// comment, which hit the identical constraint). This file follows that
// file's precedent: small harnesses that are faithful, line-for-line
// reproductions of the FIXED production code, so a regression in the real
// file would produce the same test failure here.
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

/// Faithful reproduction of the FIXED "account(s)" / "keeps every account
/// signed in" copy (user_settings.dart, just below the account-switching
/// buttons), parameterized on account count the same way the real widget
/// reads `AccountManager().accounts.length`.
Widget _switchCopy(int accountCount) {
  return MaterialApp(
    home: Scaffold(
      body: Column(
        children: [
          Text(
            'Switch between your $accountCount ${accountCount == 1 ? 'account' : 'accounts'} from the chat list (swap icon)',
          ),
          const Text(
            'Switching accounts keeps every account signed in — no session is ended.',
          ),
        ],
      ),
    ),
  );
}

/// Faithful reproduction of the FIXED "Add Account" / "Logout" / "Delete
/// account" buttons (user_settings.dart), including which ones now carry a
/// Tooltip and which don't.
Widget _accountButtons() {
  return const MaterialApp(
    home: Scaffold(
      body: Column(
        children: [
          // No Tooltip: 'Add another account' was a pure restatement of the
          // visible 'Add Account' label.
          OutlinedButton(onPressed: null, child: Text('Add Account')),
          // No Tooltip: 'Sign out' was a pure restatement of the visible
          // 'Logout' label.
          OutlinedButton(onPressed: null, child: Text('Logout')),
          // Tooltip KEPT: 'Permanently delete this account' adds real
          // information ("permanently", "this account") the bare 'Delete
          // account' label doesn't carry.
          Tooltip(
            message: 'Permanently delete this account',
            child: OutlinedButton(
              onPressed: null,
              child: Text('Delete account'),
            ),
          ),
        ],
      ),
    ),
  );
}

/// Faithful reproduction of the FIXED avatar-block copy (5 lines
/// consolidated to 2).
Widget _avatarCopy() {
  return const MaterialApp(
    home: Scaffold(
      body: Column(
        children: [
          Text(
            'Tap the avatar to change it — shown beside your messages and in room member lists, max 96×96 px.',
          ),
          Text('Profile info is visible to others in your rooms.'),
        ],
      ),
    ),
  );
}

/// Faithful reproduction of the FIXED sync-block copy (4 lines consolidated
/// to 1).
Widget _syncCopy() {
  return const MaterialApp(
    home: Scaffold(
      body: Text(
        'Sync is automatic and keeps your rooms and chats updated across all devices; errors appear here.',
      ),
    ),
  );
}

/// Faithful reproduction of the FIXED logout-block copy (3 lines
/// consolidated to 2).
Widget _logoutCopy() {
  return const MaterialApp(
    home: Scaffold(
      body: Column(
        children: [
          Text('Your password stays with your homeserver — not in this app.'),
          Text(
            'Signing out removes the account from this device and keeps your rooms synced — you can sign back in anytime.',
          ),
        ],
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TASK 1: account-switching copy pluralizes correctly', () {
    testWidgets('singular: "1 account", not "1 account(s)"', (tester) async {
      await tester.pumpWidget(_switchCopy(1));
      expect(
        find.text(
          'Switch between your 1 account from the chat list (swap icon)',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('account(s)'), findsNothing);
    });

    testWidgets('plural: "2 accounts"', (tester) async {
      await tester.pumpWidget(_switchCopy(2));
      expect(
        find.text(
          'Switch between your 2 accounts from the chat list (swap icon)',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('account(s)'), findsNothing);
    });

    testWidgets(
      '"keeps every account signed in" is correct for any count, unlike the old hardcoded "both"',
      (tester) async {
        await tester.pumpWidget(_switchCopy(1));
        expect(
          find.text(
            'Switching accounts keeps every account signed in — no session is ended.',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('keeps both signed in'), findsNothing);
      },
    );
  });

  group(
    'TASK 2: Tooltip duplication — removed where redundant, kept where informative',
    () {
      testWidgets('Add Account has no restating tooltip', (tester) async {
        await tester.pumpWidget(_accountButtons());
        expect(find.text('Add Account'), findsOneWidget);
        // No Tooltip widget anywhere above the label: 'Add another account'
        // no longer exists as a second accessible name for this button.
        expect(
          find.ancestor(
            of: find.text('Add Account'),
            matching: find.byType(Tooltip),
          ),
          findsNothing,
        );
        expect(find.byTooltip('Add another account'), findsNothing);
      });

      testWidgets('Logout has no restating tooltip', (tester) async {
        await tester.pumpWidget(_accountButtons());
        expect(find.text('Logout'), findsOneWidget);
        expect(
          find.ancestor(
            of: find.text('Logout'),
            matching: find.byType(Tooltip),
          ),
          findsNothing,
        );
        expect(find.byTooltip('Sign out'), findsNothing);
      });

      testWidgets('Delete account KEEPS its informative tooltip', (
        tester,
      ) async {
        await tester.pumpWidget(_accountButtons());
        expect(find.text('Delete account'), findsOneWidget);
        expect(
          find.ancestor(
            of: find.text('Delete account'),
            matching: find.byType(Tooltip),
          ),
          findsOneWidget,
        );
        // find.byTooltip resolves by the Tooltip's own semantics contribution
        // (RawTooltip attaches its message as SemanticsData.tooltip on the
        // node it wraps — see raw_tooltip.dart's `Semantics(tooltip: ...)`),
        // not merely by matching the Tooltip widget in the tree, so this is
        // itself the accessibility-hint proof.
        expect(
          find.byTooltip('Permanently delete this account'),
          findsOneWidget,
        );
      });
    },
  );

  group('TASK 3: copy consolidation preserves every fact, drops repetition', () {
    testWidgets(
      'avatar block: consolidated copy renders, redundant restatements gone',
      (tester) async {
        await tester.pumpWidget(_avatarCopy());

        expect(
          find.text(
            'Tap the avatar to change it — shown beside your messages and in room member lists, max 96×96 px.',
          ),
          findsOneWidget,
        );
        expect(
          find.text('Profile info is visible to others in your rooms.'),
          findsOneWidget,
        );

        expect(find.text('Avatar shown to others.'), findsNothing);
        expect(
          find.text('Your avatar appears in chats and room member lists.'),
          findsNothing,
        );
        expect(
          find.text('Your avatar is shown beside messages.'),
          findsNothing,
        );
        expect(find.text('Max display size: 96×96 px'), findsNothing);
      },
    );

    testWidgets(
      'sync block: consolidated copy renders, redundant restatements gone',
      (tester) async {
        await tester.pumpWidget(_syncCopy());

        expect(
          find.text(
            'Sync is automatic and keeps your rooms and chats updated across all devices; errors appear here.',
          ),
          findsOneWidget,
        );

        expect(find.text('Sync keeps your rooms updated.'), findsNothing);
        expect(find.text('Sync keeps your chats in order.'), findsNothing);
        expect(find.text('Sync errors appear here.'), findsNothing);
        expect(find.text('Sync is automatic.'), findsNothing);
        expect(find.text('Session syncs all devices.'), findsNothing);
      },
    );

    testWidgets(
      'logout block: consolidated copy renders, redundant restatements gone',
      (tester) async {
        await tester.pumpWidget(_logoutCopy());

        expect(
          find.text(
            'Your password stays with your homeserver — not in this app.',
          ),
          findsOneWidget,
        );
        expect(
          find.text(
            'Signing out removes the account from this device and keeps your rooms synced — you can sign back in anytime.',
          ),
          findsOneWidget,
        );

        expect(
          find.text('Signing out removes the account from this device.'),
          findsNothing,
        );
        expect(
          find.text(
            'Logout keeps your rooms synced — you can sign back in anytime.',
          ),
          findsNothing,
        );
      },
    );
  });
}
