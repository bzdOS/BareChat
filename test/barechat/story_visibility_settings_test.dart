// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Widget tests for BCStoryVisibilitySettings (REQ-MISC-018): the
// add/remove-viewer flows, the FC #272 bridge warning, the FC #265 privacy
// blurb, and — the one this codebase is most likely to get subtly wrong per
// FC #268 — that the page re-fetches instead of showing a stale viewer list
// after the active account changes.
//
// BareChatBackend.listStoryViewers/inviteStoryViewer/removeStoryViewer now
// call into S1's real, story-room-backed FFI, which needs a live logged-in
// session that a widget-test sandbox doesn't have — so these tests drive
// the page through its [BCStoryVisibilitySettings.viewerBackend] DI seam
// with an in-memory fake instead (see story_visibility_settings.dart's
// `StoryViewerBackend` for why that seam exists), the same pattern
// story_composer_test.dart uses for `StoryPoster`.
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/ui/story_visibility_settings.dart';
import 'package:barechat/barechat/ui/widgets/dialogs.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

/// Records everything invite/removeStoryViewer were called with, and lets
/// each test drive its own in-memory viewer list directly (including to
/// simulate the data-layer side of an account switch — see the FC #268
/// group below).
class _FakeStoryViewerBackend implements StoryViewerBackend {
  final List<Map<String, dynamic>> viewers = [];

  @override
  Future<List<Map<String, dynamic>>> listStoryViewers() async =>
      List<Map<String, dynamic>>.from(viewers);

  @override
  Future<void> inviteStoryViewer(String userId) async {
    if (!viewers.any((v) => v['user_id'] == userId)) {
      viewers.add({'user_id': userId, 'display_name': '', 'avatar_url': ''});
    }
  }

  @override
  Future<void> removeStoryViewer(String userId) async {
    viewers.removeWhere((v) => v['user_id'] == userId);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AccountManager().load();
  });

  Widget pageUnderTest(StoryViewerBackend backend) => MaterialApp(
    localizationsDelegates: L10n.localizationsDelegates,
    supportedLocales: L10n.supportedLocales,
    home: BCStoryVisibilitySettings(viewerBackend: backend),
  );

  // covers: REQ-MISC-018
  group('REQ-MISC-018: who can view my story', () {
    testWidgets(
      'FC #265: shows the privacy blurb — nobody is suggested automatically',
      (tester) async {
        await tester.pumpWidget(pageUnderTest(_FakeStoryViewerBackend()));
        await tester.pumpAndSettle();

        expect(
          find.textContaining(
            'Only people you explicitly add here can see your story',
          ),
          findsOneWidget,
        );
        expect(
          find.textContaining('Nobody is suggested automatically'),
          findsOneWidget,
        );
      },
    );

    testWidgets('shows an empty state when there are no viewers yet', (
      tester,
    ) async {
      await tester.pumpWidget(pageUnderTest(_FakeStoryViewerBackend()));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('No one can see your story yet'),
        findsOneWidget,
      );
    });

    testWidgets('lists viewers already returned by listStoryViewers()', (
      tester,
    ) async {
      final backend = _FakeStoryViewerBackend();
      await backend.inviteStoryViewer('@alice:example.org');

      await tester.pumpWidget(pageUnderTest(backend));
      await tester.pumpAndSettle();

      expect(find.text('@alice:example.org'), findsOneWidget);
      expect(
        find.textContaining('No one can see your story yet'),
        findsNothing,
      );
    });

    testWidgets(
      'Add Viewer: entering a plain user id invites them without any warning',
      (tester) async {
        final backend = _FakeStoryViewerBackend();
        await tester.pumpWidget(pageUnderTest(backend));
        await tester.pumpAndSettle();

        await tester.tap(
          find.widgetWithText(FloatingActionButton, 'Add Viewer'),
        );
        await tester.pumpAndSettle();
        expect(find.byType(BCInputDialog), findsOneWidget);

        await tester.enterText(find.byType(TextField), '@bob:example.org');
        await tester.tap(find.widgetWithText(FilledButton, 'Ok'));
        await tester.pumpAndSettle();

        // No bridge warning for a normal-looking id.
        expect(find.text('Bridged account'), findsNothing);
        expect(find.text('@bob:example.org'), findsOneWidget);

        final stored = await backend.listStoryViewers();
        expect(stored.map((v) => v['user_id']), contains('@bob:example.org'));
      },
    );

    testWidgets(
      'Remove viewer: removes them from the list and revokes via removeStoryViewer()',
      (tester) async {
        final backend = _FakeStoryViewerBackend();
        await backend.inviteStoryViewer('@carol:example.org');

        await tester.pumpWidget(pageUnderTest(backend));
        await tester.pumpAndSettle();
        expect(find.text('@carol:example.org'), findsOneWidget);

        await tester.tap(findGlyph(BCIcons.userMinus));
        await tester.pumpAndSettle();
        // confirmDialog's destructive confirm button.
        await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
        await tester.pumpAndSettle();

        expect(find.text('@carol:example.org'), findsNothing);
        final stored = await backend.listStoryViewers();
        expect(
          stored.map((v) => v['user_id']),
          isNot(contains('@carol:example.org')),
        );
      },
    );

    group('FC #272: bridged-account warning', () {
      testWidgets(
        'warns (but does not block) when the id looks bridged, and adding anyway invites them',
        (tester) async {
          final backend = _FakeStoryViewerBackend();
          await tester.pumpWidget(pageUnderTest(backend));
          await tester.pumpAndSettle();

          await tester.tap(
            find.widgetWithText(FloatingActionButton, 'Add Viewer'),
          );
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byType(TextField),
            '@_telegram_12345:example.org',
          );
          await tester.tap(find.widgetWithText(FilledButton, 'Ok'));
          await tester.pumpAndSettle();

          expect(find.text('Bridged account'), findsOneWidget);
          expect(
            find.textContaining('telegram-bridged account'),
            findsOneWidget,
          );

          await tester.tap(find.widgetWithText(FilledButton, 'Add anyway'));
          await tester.pumpAndSettle();

          expect(find.text('@_telegram_12345:example.org'), findsOneWidget);
          final stored = await backend.listStoryViewers();
          expect(
            stored.map((v) => v['user_id']),
            contains('@_telegram_12345:example.org'),
          );
        },
      );

      testWidgets('cancelling the bridge warning does not invite them', (
        tester,
      ) async {
        final backend = _FakeStoryViewerBackend();
        await tester.pumpWidget(pageUnderTest(backend));
        await tester.pumpAndSettle();

        await tester.tap(
          find.widgetWithText(FloatingActionButton, 'Add Viewer'),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byType(TextField),
          '@_signal_98765:example.org',
        );
        await tester.tap(find.widgetWithText(FilledButton, 'Ok'));
        await tester.pumpAndSettle();

        expect(find.text('Bridged account'), findsOneWidget);
        await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
        await tester.pumpAndSettle();

        expect(find.text('@_signal_98765:example.org'), findsNothing);
        final stored = await backend.listStoryViewers();
        expect(
          stored.map((v) => v['user_id']),
          isNot(contains('@_signal_98765:example.org')),
        );
      });
    });

    // covers: REQ-MISC-018
    group('REQ-MISC-018: excluding bots and bridged users', () {
      testWidgets(
        'flags an already-listed bridge-pattern viewer with a badge and the '
        '"exclude" banner, but leaves a normal viewer unflagged',
        (tester) async {
          final backend = _FakeStoryViewerBackend();
          await backend.inviteStoryViewer('@dave:example.org');
          await backend.inviteStoryViewer('@_telegram_12345:example.com');

          await tester.pumpWidget(pageUnderTest(backend));
          await tester.pumpAndSettle();

          // Bulk-exclude banner names exactly the one bridged viewer.
          expect(
            find.textContaining('1 bridged/bot account can currently see'),
            findsOneWidget,
          );
          expect(
            find.widgetWithText(TextButton, 'Exclude all'),
            findsOneWidget,
          );

          // Per-viewer badge: one smart_toy icon for the bridged viewer's
          // row, none contributed by the normal viewer's row.
          expect(findGlyph(BCIcons.bot), findsNWidgets(2));
          expect(
            find.byWidgetPredicate(
              (w) => w is Tooltip && w.message == 'telegram-bridged account',
            ),
            findsOneWidget,
          );

          // Both viewers are still listed — flagging is not the same as
          // removing.
          expect(find.text('@dave:example.org'), findsOneWidget);
          expect(find.text('@_telegram_12345:example.com'), findsOneWidget);
        },
      );

      testWidgets(
        'no banner or badge at all when every viewer looks like a normal '
        'account',
        (tester) async {
          final backend = _FakeStoryViewerBackend();
          await backend.inviteStoryViewer('@erin:example.org');

          await tester.pumpWidget(pageUnderTest(backend));
          await tester.pumpAndSettle();

          expect(find.textContaining('bridged/bot account'), findsNothing);
          expect(findGlyph(BCIcons.bot), findsNothing);
        },
      );

      testWidgets(
        '"Exclude all" removes every bridge-pattern viewer from the story\'s '
        'visibility list via removeStoryViewer, and leaves normal viewers alone',
        (tester) async {
          final backend = _FakeStoryViewerBackend();
          await backend.inviteStoryViewer('@frank:example.org');
          await backend.inviteStoryViewer('@_telegram_111:example.com');
          await backend.inviteStoryViewer('@_signal_222:example.com');

          await tester.pumpWidget(pageUnderTest(backend));
          await tester.pumpAndSettle();

          expect(
            find.textContaining('2 bridged/bot accounts can currently see'),
            findsOneWidget,
          );

          await tester.tap(find.widgetWithText(TextButton, 'Exclude all'));
          await tester.pumpAndSettle();
          expect(find.text('Exclude bridged accounts'), findsOneWidget);
          await tester.tap(find.widgetWithText(FilledButton, 'Exclude all'));
          await tester.pumpAndSettle();

          // The two bridge-pattern viewers are gone from both the UI and
          // the backing store's actual allowlist — this is a real
          // exclusion, not just a UI-level warning.
          expect(find.text('@_telegram_111:example.com'), findsNothing);
          expect(find.text('@_signal_222:example.com'), findsNothing);
          expect(find.textContaining('bridged/bot account'), findsNothing);
          expect(findGlyph(BCIcons.bot), findsNothing);

          final stored = await backend.listStoryViewers();
          final storedIds = stored.map((v) => v['user_id']);
          expect(storedIds, isNot(contains('@_telegram_111:example.com')));
          expect(storedIds, isNot(contains('@_signal_222:example.com')));

          // The one normal-looking viewer is unaffected by the bulk
          // exclude.
          expect(find.text('@frank:example.org'), findsOneWidget);
          expect(storedIds, contains('@frank:example.org'));
        },
      );

      testWidgets(
        'cancelling the "Exclude all" confirm dialog removes nobody',
        (tester) async {
          final backend = _FakeStoryViewerBackend();
          await backend.inviteStoryViewer('@_whatsapp_333:example.com');

          await tester.pumpWidget(pageUnderTest(backend));
          await tester.pumpAndSettle();

          await tester.tap(find.widgetWithText(TextButton, 'Exclude all'));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
          await tester.pumpAndSettle();

          expect(find.text('@_whatsapp_333:example.com'), findsOneWidget);
          final stored = await backend.listStoryViewers();
          expect(
            stored.map((v) => v['user_id']),
            contains('@_whatsapp_333:example.com'),
          );
        },
      );
    });

    group('FC #268: multi-account correctness', () {
      testWidgets(
        're-fetches viewers on an AccountManager change instead of showing a stale list',
        (tester) async {
          final backend = _FakeStoryViewerBackend();
          // Seed "account A"'s viewer.
          await backend.inviteStoryViewer('@a-viewer:example.org');

          await tester.pumpWidget(pageUnderTest(backend));
          await tester.pumpAndSettle();
          expect(find.text('@a-viewer:example.org'), findsOneWidget);
          expect(find.text('@b-viewer:example.org'), findsNothing);

          // Simulate "the active account changed" at the data layer (a real
          // AccountManager().switchTo re-initializes BareChatBackend against
          // the new account's own db, which naturally makes listStoryViewers()
          // return that account's own data). What this test actually asserts
          // is the UI-side half: does the page notice and re-fetch, or does
          // it keep showing whatever it loaded once at initState?
          await backend.removeStoryViewer('@a-viewer:example.org');
          await backend.inviteStoryViewer('@b-viewer:example.org');

          // Without any account-change signal, a *buggy* (caching) version of
          // this page would still show the stale entry here — nothing has
          // told it to reload yet.
          await tester.pump();
          expect(
            find.text('@a-viewer:example.org'),
            findsOneWidget,
            reason: 'sanity check: the page should not be polling on its own',
          );

          // AccountManager().load() unconditionally calls notifyListeners() —
          // the same signal a real account switch fires (see
          // AccountManager.switchTo) — without requiring a live Matrix login,
          // which this test sandbox has no native library for.
          await AccountManager().load();
          await tester.pumpAndSettle();

          expect(
            find.text('@a-viewer:example.org'),
            findsNothing,
            reason: 'stale pre-switch viewer must not still be shown',
          );
          expect(
            find.text('@b-viewer:example.org'),
            findsOneWidget,
            reason: 'must reflect the freshly-fetched viewer list',
          );
        },
      );

      testWidgets(
        'an AccountManager change after this page is disposed does not crash',
        (tester) async {
          await tester.pumpWidget(pageUnderTest(_FakeStoryViewerBackend()));
          await tester.pumpAndSettle();

          // Navigate away so BCStoryVisibilitySettings is disposed.
          await tester.pumpWidget(
            const MaterialApp(
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              home: Scaffold(body: Text('elsewhere')),
            ),
          );
          await tester.pumpAndSettle();

          // dispose() removes the AccountManager listener (see its body) so
          // this doesn't even reach _load()'s own `mounted` guards; either
          // way, this must not throw ("setState() called after dispose()").
          await AccountManager().load();
          await tester.pump();
          // No exception reaching here is the assertion.
        },
      );
    });

    // REQ-PLAT-033 (tablet layout follow-up sweep): the "Exclude all
    // bridged" banner row and the per-viewer Card/ListTile row (avatar +
    // long name/user id + bridged icon + remove button) had no dedicated
    // check at tablet-class widths, including a short-and-wide landscape
    // shape a real tablet in landscape often uses.
    // covers: REQ-PLAT-033
    group('REQ-PLAT-033: tablet-width layout', () {
      for (final size in const [Size(768, 1024), Size(1024, 600)]) {
        testWidgets(
          'a mixed list of long-named and bridged viewers renders '
          'with no overflow at ${size.width.toInt()}x${size.height.toInt()}',
          (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            final backend = _FakeStoryViewerBackend();
            backend.viewers.addAll([
              {
                'user_id': '@alice:example.org',
                'display_name': 'A Genuinely Very Long Display Name Number 1',
                'avatar_url': '',
              },
              {
                'user_id': '@_telegram_12345:example.org',
                'display_name':
                    'A Genuinely Very Long Bridged Display Name Number 2',
                'avatar_url': '',
              },
            ]);

            await tester.pumpWidget(pageUnderTest(backend));
            await tester.pumpAndSettle();

            expect(tester.takeException(), isNull);
          },
        );
      }
    });
  });
}
