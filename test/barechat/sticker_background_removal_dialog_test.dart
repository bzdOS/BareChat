// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-EMOJI-004: BCBackgroundRemovalDialog (sticker_manager.dart) is the
// real per-import "remove backgrounds automatically?" opt-in shown before
// a pack's images are uploaded — a standalone widget touching no live
// Matrix backend, so its Skip/Remove-backgrounds choice is directly
// widget-testable, same as manage_packs_dialog_test.dart's coverage of
// BCManagePacksDialog.
import 'package:barechat/barechat/ui/sticker_manager.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<bool?> pumpAndOpen(WidgetTester tester) async {
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                result = await showDialog<bool>(
                  context: context,
                  builder: (_) => const BCBackgroundRemovalDialog(),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    // Nonzero-duration pump: L10n's generated delegate uses deferred
    // (`loadLibrary()`) per-locale imports, whose completion is
    // timer-based — a bare frame never lets that timer fire, so nothing
    // under `Localizations` (including this "open" button) mounts yet.
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return result;
  }

  testWidgets('shows the explanation and both choices', (tester) async {
    await pumpAndOpen(tester);
    expect(find.text('Remove backgrounds automatically?'), findsOneWidget);
    expect(find.text('Skip'), findsOneWidget);
    expect(find.text('Remove backgrounds'), findsOneWidget);
  });

  testWidgets('tapping Remove backgrounds resolves true', (tester) async {
    await pumpAndOpen(tester);
    await tester.tap(find.text('Remove backgrounds'));
    await tester.pumpAndSettle();
    expect(find.text('Remove backgrounds automatically?'), findsNothing);
  });

  testWidgets('tapping Skip resolves false, not true', (tester) async {
    late bool? resolved;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                resolved = await showDialog<bool>(
                  context: context,
                  builder: (_) => const BCBackgroundRemovalDialog(),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    // Nonzero-duration pump: L10n's generated delegate uses deferred
    // (`loadLibrary()`) per-locale imports, whose completion is
    // timer-based — a bare frame never lets that timer fire, so nothing
    // under `Localizations` (including this "open" button) mounts yet.
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Skip'));
    await tester.pumpAndSettle();
    expect(resolved, false);
  });

  testWidgets(
    'tapping Remove backgrounds resolves exactly true (not just non-null)',
    (tester) async {
      bool? resolved;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  resolved = await showDialog<bool>(
                    context: context,
                    builder: (_) => const BCBackgroundRemovalDialog(),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      // Nonzero-duration pump: L10n's generated delegate uses deferred
      // (`loadLibrary()`) per-locale imports, whose completion is
      // timer-based — a bare frame never lets that timer fire, so nothing
      // under `Localizations` (including this "open" button) mounts yet.
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove backgrounds'));
      await tester.pumpAndSettle();
      expect(resolved, true);
    },
  );
}
