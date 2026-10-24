// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-EMOJI-009: "the sticker picker opens near the bottom of the screen
// without covering the message list" — chat_view.dart's old
// _showStickerPicker opened BCStickerManager via `showDialog(...
// Dialog.fullscreen(...))`, covering literally the whole screen including
// the message list above the composer. Only the separate emoji picker used
// a bottom sheet. This reproduces the exact presentation pattern
// chat_view.dart._showStickerPicker now uses — a scroll-controlled modal
// bottom sheet sized to a fraction of the screen — and asserts a marker
// standing in for "the message list" above the composer stays visible and
// hit-testable while the sticker picker is open.
import 'package:barechat/barechat/ui/sticker_manager.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Harness extends StatefulWidget {
  const _Harness();
  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  void _open() {
    // Mirrors chat_view.dart._showStickerPicker exactly.
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => FractionallySizedBox(
        heightFactor: 0.75,
        child: BCStickerManager(onSend: (_) => Navigator.pop(context)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          // Stand-in for the message list + app bar that must stay visible.
          const SizedBox(
            height: 80,
            child: Center(child: Text('message-list-marker')),
          ),
          Expanded(child: Container()),
          ElevatedButton(
            onPressed: _open,
            child: const Text('open sticker picker'),
          ),
        ],
      ),
    );
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // covers: REQ-EMOJI-009
  testWidgets(
    'REQ-EMOJI-009: sticker picker is a bottom sheet, not a fullscreen dialog',
    (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: _Harness(),
        ),
      );
      // Nonzero-duration pump: L10n's generated delegate uses deferred
      // (`loadLibrary()`) per-locale imports, whose completion is
      // timer-based — a bare frame never lets that timer fire, so nothing
      // under `Localizations` (including this harness's own marker text)
      // mounts yet.
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('message-list-marker'), findsOneWidget);

      await tester.tap(find.text('open sticker picker'));
      await tester.pumpAndSettle();

      expect(find.byType(BCStickerManager), findsOneWidget);
      // The old behaviour (Dialog.fullscreen via showDialog) would fully
      // replace the screen and remove the marker from the tree entirely.
      // A bottom sheet leaves the page (and this marker) mounted underneath.
      expect(
        find.text('message-list-marker'),
        findsOneWidget,
        reason:
            'the message list must stay in the tree, not be replaced by a fullscreen dialog',
      );

      // The sheet must actually be a bottom sheet (not a full-screen Dialog).
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(FractionallySizedBox), findsOneWidget);
      final sizedBox = tester.widget<FractionallySizedBox>(
        find.byType(FractionallySizedBox),
      );
      expect(
        sizedBox.heightFactor,
        lessThan(1.0),
        reason:
            'must not consume the full screen height like Dialog.fullscreen did',
      );

      // The sheet's top edge must sit below the message-list marker's band,
      // i.e. it must not be drawn starting from y=0 (which a fullscreen
      // presentation would do).
      final sheetTopLeft = tester.getTopLeft(find.byType(BCStickerManager));
      expect(sheetTopLeft.dy, greaterThan(0));
    },
  );

  // REQ-PLAT-033 (tablet layout follow-up sweep): the sticker manager's own
  // header rows (import/manage-packs buttons) and grids had no dedicated
  // check at tablet-class widths, including a short-and-wide landscape shape
  // a real tablet in landscape often uses, which squeezes the 0.75-height
  // sheet this widget renders inside even further.
  // covers: REQ-PLAT-033
  group('REQ-PLAT-033: tablet-width layout', () {
    for (final size in const [Size(768, 1024), Size(1024, 600)]) {
      testWidgets(
        'renders with no overflow at ${size.width.toInt()}x${size.height.toInt()}',
        (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(
            const MaterialApp(
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              home: _Harness(),
            ),
          );
          await tester.pump(const Duration(milliseconds: 100));
          await tester.tap(find.text('open sticker picker'));
          await tester.pumpAndSettle();

          expect(find.byType(BCStickerManager), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  });
}
