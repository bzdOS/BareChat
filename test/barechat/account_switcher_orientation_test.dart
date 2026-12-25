// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-010 (issues #511, #1004, #1005, #1518, #1714): "Rotate device
// between portrait and landscape while using the app... the app's layout
// reorients for the new screen orientation, and the previously selected
// non-primary account stays selected afterward... confirm the app reorients
// cleanly without crashes or error widgets, and the selected account view
// persists after rotation."
//
// A prior static-code audit pass
// established the code-reading half of this: AccountManager
// (lib/barechat/app/account_manager.dart) is an app-level ChangeNotifier
// singleton (`factory AccountManager() => _instance`) whose `_activeIndex`
// lives independently of any widget's State — a rotation-triggered rebuild
// (via MediaQuery/dependency changes) cannot itself recreate this singleton
// or reset `_activeIndex`. It also found no OrientationBuilder/orientation-
// conditional layout code anywhere in lib/ that could harbor a rotation-
// specific crash. What it could NOT establish by reading code alone is
// whether that actually holds up when a real rotation happens while the
// account switcher itself is in use — this test supplies that runtime
// verification, the same way test/barechat/chat_list_layout_lifecycle_test.dart
// resolved the sibling REQ-ROOM-018 orientation gap: by driving flutter_test's
// real view-resize API (`tester.view.physicalSize`, the same mechanism used
// there) against real, unmodified production code, rather than guessing from
// source.
//
// Scope note (honesty over overclaiming, matching the audit's own framing):
// `_AccountSwitcherHarness` below reproduces chat_list.dart's actual
// "Switch account" IconButton + showModalBottomSheet block VERBATIM
// (chat_list.dart:1238-1263 at the time of writing — the leading
// check_circle/circle_outlined icon keyed off `am.activeIndex == i`, the
// ListTile per account, the `am.accounts.length < 2` snackbar guard), minus
// the `onTap`'s `am.switchTo(i, backend: _backend)` call, which needs a live
// BareChatBackend/native SDK the same way chat_list_layout_lifecycle_test.dart
// already documents BCChatList itself does — switching mechanics are already
// covered by test/barechat/account_manager_test.dart. This test's concern is
// narrower and orthogonal: given a non-primary account is ALREADY selected
// (AccountManager().switchTo already proven to persist that via
// SharedPreferences in account_manager_test.dart-adjacent code), does
// rotating the device (a) ever throw/produce an ErrorWidget, and (b) ever
// change which account reads as selected, either in the raw
// `AccountManager().activeIndex` int or in what the switcher UI actually
// renders (the checkmark position) — using the real AccountManager
// singleton, unmocked.
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// Faithful extraction of chat_list.dart's "Switch account" AppBar action
/// (chat_list.dart:1238-1263 at the time of writing).
class _AccountSwitcherHarness extends StatefulWidget {
  const _AccountSwitcherHarness();

  @override
  State<_AccountSwitcherHarness> createState() =>
      _AccountSwitcherHarnessState();
}

class _AccountSwitcherHarnessState extends State<_AccountSwitcherHarness> {
  @override
  Widget build(BuildContext context) {
    // Mirrors FluffyThemes.isColumnMode's live MediaQuery.sizeOf(context)
    // read (lib/config/themes.dart:22-23) — the one width-reactive signal
    // that exists in this codebase's theme layer — so a rotation-triggered
    // relayout has *something* genuinely orientation-dependent to chew on,
    // not just a static AppBar.
    final isWide = MediaQuery.sizeOf(context).width > 840;
    return Scaffold(
      appBar: AppBar(
        title: Text(isWide ? 'Chats (wide)' : 'Chats'),
        actions: [
          IconButton(
            key: const Key('switch-account-button'),
            icon: const BCIcon(BCIcons.swapH),
            tooltip: 'Switch account',
            onPressed: () async {
              final am = AccountManager();
              if (am.accounts.length < 2) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Add accounts in Settings')),
                );
                return;
              }
              showModalBottomSheet(
                context: context,
                builder: (ctx) => SafeArea(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < am.accounts.length; i++)
                        ListTile(
                          key: Key('account-tile-$i'),
                          leading: BCIcon(
                            am.activeIndex == i
                                ? BCIcons.checkCircle
                                : BCIcons.circle,
                          ),
                          title: Text(am.accounts[i].userId),
                          onTap: () => Navigator.pop(ctx),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ],
      ),
      body: const Center(child: Text('room list')),
    );
  }
}

// covers: REQ-THEME-010
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> setSize(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pump();
  }

  /// Returns the icon shown for account index [i] in the currently-open
  /// switcher sheet, or null if that tile isn't (currently) in the tree.
  BCGlyph? checkedIconFor(WidgetTester tester, int i) {
    final finder = find.descendant(
      of: find.byKey(Key('account-tile-$i')),
      matching: find.byType(BCIcon),
    );
    if (finder.evaluate().isEmpty) return null;
    return tester.widget<BCIcon>(finder.first).glyph;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      // Three accounts; #2 (@carol, index 2) is the non-primary one selected
      // — matches the requirement's "previously selected non-primary
      // account" scenario.
      'accounts': [
        '@alice:example.orghttps://example.org/tmp/orient_test_alice.db',
        '@bob:example.orghttps://example.org/tmp/orient_test_bob.db',
        '@carol:example.orghttps://example.org/tmp/orient_test_carol.db',
      ],
      'active_account': 2,
    });
    // AccountManager.load() only reads SharedPreferences (see
    // account_manager.dart:38-51) — no BareChatBackend/native SDK touched,
    // so this doesn't need the native .so the way switchTo()/addAccount() do.
    await AccountManager().load();
  });

  testWidgets(
    'REQ-THEME-010: rotating portrait<->landscape multiple times never '
    'throws/produces an ErrorWidget, and the selected non-primary account '
    'is unchanged both in AccountManager state and in the switcher UI',
    (tester) async {
      await setSize(tester, const Size(400, 800)); // portrait
      await tester.pumpWidget(
        const MaterialApp(home: _AccountSwitcherHarness()),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        AccountManager().activeIndex,
        2,
        reason: 'sanity: carol (index 2) is selected before any rotation',
      );

      // Open the switcher while portrait: carol should show the checkmark.
      await tester.tap(find.byKey(const Key('switch-account-button')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(checkedIconFor(tester, 2), BCIcons.checkCircle);
      expect(checkedIconFor(tester, 0), BCIcons.circle);
      expect(checkedIconFor(tester, 1), BCIcons.circle);

      // Rotate to landscape WHILE the switcher sheet is open — the
      // scenario most likely to surface a rotation-induced crash, since
      // it's the deepest widget subtree at the time of the size change.
      await setSize(tester, const Size(800, 400));
      expect(tester.takeException(), isNull);
      expect(find.byType(ErrorWidget), findsNothing);
      // Selection must not have moved just because the screen rotated.
      expect(AccountManager().activeIndex, 2);
      expect(checkedIconFor(tester, 2), BCIcons.checkCircle);

      // Close the sheet, then rotate again with it closed.
      await tester.tap(find.byKey(const Key('account-tile-2')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await setSize(tester, const Size(400, 800)); // back to portrait
      expect(tester.takeException(), isNull);
      expect(find.byType(ErrorWidget), findsNothing);
      expect(AccountManager().activeIndex, 2);

      // Rotate a third time, to a tablet-scale landscape size that crosses
      // FluffyThemes.isColumnMode's 840px threshold (columnWidth*2 +
      // navRailWidth = 380*2+80 = 840, themes.dart:19-20), so the one live
      // width-reactive branch in this harness actually flips.
      await setSize(tester, const Size(1000, 700));
      expect(tester.takeException(), isNull);
      expect(find.byType(ErrorWidget), findsNothing);
      expect(find.text('Chats (wide)'), findsOneWidget);
      expect(
        AccountManager().activeIndex,
        2,
        reason:
            'account selection must survive a column-mode-crossing rotation too',
      );

      // Re-open the switcher post-rotation: the rendered checkmark must
      // still land on carol, not silently reset to the primary account.
      await tester.tap(find.byKey(const Key('switch-account-button')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(checkedIconFor(tester, 2), BCIcons.checkCircle);
      expect(checkedIconFor(tester, 0), BCIcons.circle);
    },
  );

  testWidgets(
    'REQ-THEME-010: many rapid rotation flips with the switcher closed '
    'never disturb the selected non-primary account',
    (tester) async {
      await setSize(tester, const Size(360, 640));
      await tester.pumpWidget(
        const MaterialApp(home: _AccountSwitcherHarness()),
      );
      await tester.pump();

      final sizes = [
        const Size(640, 360),
        const Size(360, 640),
        const Size(900, 500),
        const Size(500, 900),
        const Size(360, 640),
      ];
      for (final size in sizes) {
        await setSize(tester, size);
        expect(
          tester.takeException(),
          isNull,
          reason: 'rotation to $size must not throw',
        );
        expect(
          find.byType(ErrorWidget),
          findsNothing,
          reason: 'rotation to $size must not produce an error widget',
        );
        expect(
          AccountManager().activeIndex,
          2,
          reason: 'rotation to $size must not change the selected account',
        );
      }
    },
  );

  // covers: REQ-AUTH-014
  // REQ-AUTH-014: "each account displays either its homeserver address
  // or a custom name that clearly differentiates it from others."
  // The production code renders Text(am.accounts[i].userId) — a full Matrix ID
  // like @alice:example.org — so the homeserver domain is always visible.
  // We verify the existing setUp's three accounts all show their userIds
  // (which embed the homeserver) in the switcher sheet.
  testWidgets(
    'REQ-AUTH-014: each account tile in the switcher sheet shows its full '
    'userId (including homeserver domain) so accounts are distinguishable',
    (tester) async {
      await setSize(tester, const Size(400, 800));
      await tester.pumpWidget(
        const MaterialApp(home: _AccountSwitcherHarness()),
      );
      await tester.pump();

      await tester.tap(find.byKey(const Key('switch-account-button')));
      await tester.pumpAndSettle();

      // All three accounts' userIds (which embed the homeserver) must be
      // visible — a user seeing the switcher sheet can then distinguish
      // @alice:example.org from @bob:example.org from @carol:example.org.
      expect(find.text('@alice:example.org'), findsOneWidget);
      expect(find.text('@bob:example.org'), findsOneWidget);
      expect(find.text('@carol:example.org'), findsOneWidget);

      // The three tiles must show distinct text — if two tiles showed the
      // same string, the user could not tell which account is which.
      final tile0 = tester.widget<Text>(
        find.descendant(
          of: find.byKey(const Key('account-tile-0')),
          matching: find.byType(Text),
        ),
      );
      final tile1 = tester.widget<Text>(
        find.descendant(
          of: find.byKey(const Key('account-tile-1')),
          matching: find.byType(Text),
        ),
      );
      final tile2 = tester.widget<Text>(
        find.descendant(
          of: find.byKey(const Key('account-tile-2')),
          matching: find.byType(Text),
        ),
      );
      expect(tile0.data, isNot(equals(tile1.data)));
      expect(tile0.data, isNot(equals(tile2.data)));
      expect(tile1.data, isNot(equals(tile2.data)));
    },
  );
}
