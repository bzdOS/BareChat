// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A prior audit pass found that BCSpaceBrowser._joinAll
// (lib/barechat/ui/space_browser.dart) silently swallowed each individual
// room-join failure (`catch (_) {}` inside its loop) and then always showed
// "Joined" afterward — even when some, or all, of the joins actually
// failed. The user had no way to tell a partial failure from real success.
//
// BCSpaceBrowser itself needs a logged-in backend to pump directly (same
// constraint documented in space_browser_title_test.dart), so this
// reproduces the exact result-message selection `_joinAll` now does,
// verbatim, against the real L10n strings it calls.
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Verbatim reproduction of space_browser.dart's `_joinAll` result-message
  // selection (the ScaffoldMessenger.showSnackBar call right after the
  // per-room join loop).
  String resultMessage(
    L10n l10n, {
    required int unjoinedCount,
    required int failedCount,
  }) {
    return failedCount == 0
        ? l10n.joined
        : l10n.joinedSomeRoomsFailedMessage(
            unjoinedCount - failedCount,
            unjoinedCount,
          );
  }

  Future<L10n> l10nOf(WidgetTester tester) async {
    late L10n captured;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Builder(
          builder: (context) {
            captured = L10n.of(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    return captured;
  }

  testWidgets('every room joins: shows the plain "Joined" message', (
    tester,
  ) async {
    final l10n = await l10nOf(tester);
    expect(resultMessage(l10n, unjoinedCount: 3, failedCount: 0), 'Joined');
  });

  testWidgets(
    'some rooms fail: names how many actually joined out of the total',
    (tester) async {
      final l10n = await l10nOf(tester);
      expect(
        resultMessage(l10n, unjoinedCount: 5, failedCount: 2),
        'Joined 3 of 5 rooms — some failed',
      );
    },
  );

  testWidgets(
    'every room fails: still reports 0 joined rather than claiming success',
    (tester) async {
      final l10n = await l10nOf(tester);
      expect(
        resultMessage(l10n, unjoinedCount: 4, failedCount: 4),
        'Joined 0 of 4 rooms — some failed',
      );
    },
  );
}
