// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Widget tests for BCImageEditor (image_editor.dart, REQ-CHAT-054's
// crop/rotate screen) — previously had zero dedicated test coverage of its
// own (test/barechat/image_editor_test.dart, despite its name, actually
// exercises the sibling BCImageFilterEditor widget, which — unlike this one
// — never calls decodeImage()/ui.instantiateImageCodec at all, so its tests
// never had to deal with what this file found below).
//
// REQ-PLAT-033 (tablet layout follow-up sweep): this screen's bottom action
// row ("Send as-is"/"Send edited") and its LayoutBuilder-based crop frame
// had never been checked at tablet-class widths for clipping/overlap.
import 'dart:typed_data';

import 'package:barechat/barechat/ui/image_editor.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Smallest valid 1x1 transparent PNG (same fixture other media-editor tests
// in this suite use — see image_editor_test.dart/story_composer_test.dart),
// so Image.memory/decodeImage work without erroring in the test harness.
final Uint8List _tinyPng = Uint8List.fromList(<int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
]);

/// Pumps [BCImageEditor] and waits for its real initState()-kicked
/// `decodeImage()` (`ui.instantiateImageCodec` under the hood) to actually
/// resolve. Found empirically while writing this file: unlike a plain
/// microtask, this Future genuinely does not complete under a bare
/// `tester.pump()` (even several in a row) — it needs real elapsed time
/// outside flutter_test's fake-async zone, the same "does not resolve under
/// fake_async's virtual clock" issue video_preview_test.dart already
/// documents for a different Future (there, a video_player controller
/// dispose) — so this uses the same fix that file's own comment points to:
/// `tester.runAsync()`. Without this, `_image` stays null forever in a
/// widget test, silently disabling every button that depends on it (Rotate,
/// Crop, "Send edited") rather than throwing — which is what made this easy
/// to miss at first (a bare `tester.pump()` loop lets the widget *build*
/// successfully, just permanently stuck showing a disabled toolbar).
Future<void> _pumpAndDecode(WidgetTester tester) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BCImageEditor(bytes: _tinyPng),
    ),
  );
  // L10n's generated delegate uses deferred (`loadLibrary()`) per-locale
  // imports, whose completion is timer-based — a bare `pump()` (zero
  // elapsed fake time) never lets that timer fire, so `Localizations`
  // never resolves and BCImageEditor never even mounts. A `pump()` with a
  // nonzero `Duration` does (confirmed by isolating this exact case), and
  // is the safe fix here since `pumpAndSettle()` would hang forever once
  // BCImageEditor's own indeterminate decode-in-progress
  // `CircularProgressIndicator` starts animating.
  await tester.pump(const Duration(milliseconds: 100));
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 50)),
  );
  await tester.pump();
}

void main() {
  group('BCImageEditor', () {
    testWidgets(
      'shows the image, rotate/crop actions, and the send buttons, all enabled',
      (tester) async {
        await _pumpAndDecode(tester);

        expect(find.text('Edit image'), findsOneWidget);
        final rotateBtn = tester.widget<IconButton>(
          find.widgetWithIcon(IconButton, Icons.rotate_right),
        );
        final cropBtn = tester.widget<IconButton>(
          find.widgetWithIcon(IconButton, Icons.crop),
        );
        expect(
          rotateBtn.onPressed,
          isNotNull,
          reason: 'decode must have completed for Rotate to be enabled',
        );
        expect(
          cropBtn.onPressed,
          isNotNull,
          reason: 'decode must have completed for Crop to be enabled',
        );
        expect(find.text('Send as-is'), findsOneWidget);
        expect(find.text('Send edited'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('starting a crop shows the crop frame', (tester) async {
      await _pumpAndDecode(tester);

      await tester.tap(find.byTooltip('Crop'));
      await tester.pump();

      expect(find.text('Apply crop & send'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    // REQ-PLAT-033: tablet-width layout — both the plain preview and the
    // active crop-frame state (the more layout-sensitive of the two, since
    // it adds a Stack of drag handles positioned relative to the available
    // width/height) checked at tablet-class widths, including a
    // short-and-wide landscape shape a real tablet in landscape often uses.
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

            await _pumpAndDecode(tester);

            expect(find.byType(BCImageEditor), findsOneWidget);
            expect(tester.takeException(), isNull);
          },
        );

        testWidgets(
          'the active crop frame renders with no overflow at ${size.width.toInt()}x${size.height.toInt()}',
          (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            await _pumpAndDecode(tester);
            await tester.tap(find.byTooltip('Crop'));
            await tester.pump();

            expect(find.text('Apply crop & send'), findsOneWidget);
            expect(tester.takeException(), isNull);
          },
        );
      }
    });
  });
}
