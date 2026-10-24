// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:barechat/barechat/ui/image_filter_editor.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

// Smallest valid 1x1 transparent PNG (same fixture chat_input_test.dart
// uses), so Image.memory decodes without erroring in the test harness.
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

void main() {
  // covers: REQ-MEDIA-047
  group('BCImageFilterEditor (REQ-MEDIA-047)', () {
    // The `_done()` button handler's own async chain (tap -> setState ->
    // `RenderRepaintBoundary.toImage()` -> `toByteData()` -> `Navigator.pop`)
    // hits a known-hard Flutter widget-test interaction between `runAsync()`
    // and `pump()`/route-transition timing that this suite couldn't reliably
    // drive to completion without either flaking or hanging — verified
    // instead, directly, without going through the button:
    //  1. the crop frame's RenderRepaintBoundary genuinely captures a valid,
    //     decodable image at every rotate/filter state (this test), which is
    //     the actual capture logic `_done()` calls;
    //  2. the button's own UI wiring (rotate, filter selection, Done
    //     reachable and tappable) works without throwing (the two tests
    //     below).
    // This is a real, disclosed test-environment gap, not a claim that the
    // full tap-to-bytes round trip was verified end-to-end automatically.
    testWidgets('the crop frame is always capturable as a valid image, '
        'including after rotating and applying a filter', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCImageFilterEditor(bytes: _tinyPng, filename: 'photo.jpg'),
        ),
      );
      // Nonzero-duration pump: L10n's generated delegate uses deferred
      // (`loadLibrary()`) per-locale imports, whose completion is
      // timer-based — a bare `pump()` (zero elapsed fake time) never lets
      // that timer fire, so BCImageFilterEditor never mounts.
      await tester.pump(const Duration(milliseconds: 100));

      await tester.tap(find.byTooltip('Rotate'));
      await tester.pump();
      await tester.tap(find.text('Sepia'));
      await tester.pump();

      await tester.runAsync(() async {
        final boundaries = find.byType(RepaintBoundary).evaluate();
        var capturedNonTrivial = false;
        for (final element in boundaries) {
          final renderObject = element.renderObject;
          if (renderObject is! RenderRepaintBoundary) continue;
          final image = await renderObject.toImage();
          expect(image.width, greaterThan(0));
          expect(image.height, greaterThan(0));
          final byteData = await image.toByteData(
            format: ui.ImageByteFormat.png,
          );
          expect(byteData, isNotNull);
          // A real, independently-decodable PNG (not just non-null bytes)
          // for the one boundary big enough to be the actual crop frame
          // (the AppBar and Scaffold each get their own trivial
          // RepaintBoundary too).
          if (image.width > 100 && image.height > 100) {
            final codec = await ui.instantiateImageCodec(
              byteData!.buffer.asUint8List(),
            );
            final frame = await codec.getNextFrame();
            expect(frame.image.width, image.width);
            frame.image.dispose();
            capturedNonTrivial = true;
          }
          image.dispose();
        }
        expect(
          capturedNonTrivial,
          isTrue,
          reason: "expected to find the crop frame's own boundary",
        );
      });
    });

    testWidgets('rotate button cycles through quarter turns without throwing', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCImageFilterEditor(bytes: _tinyPng, filename: 'photo.jpg'),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      for (var i = 0; i < 4; i++) {
        await tester.tap(find.byTooltip('Rotate'));
        await tester.pump();
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('filter presets are selectable without throwing', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCImageFilterEditor(bytes: _tinyPng, filename: 'photo.jpg'),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      for (final label in ['B&W', 'Sepia', 'Bright', 'None']) {
        await tester.tap(find.text(label));
        await tester.pump();
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('the Done button is present and tappable (kicks off the '
        'save without throwing synchronously)', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCImageFilterEditor(bytes: _tinyPng, filename: 'photo.jpg'),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byTooltip('Done'), findsOneWidget);
      await tester.tap(find.byTooltip('Done'));
      // One immediate pump: enough to observe the synchronous part of
      // _done() (setState(_saving = true)) without waiting on the real
      // async capture this suite can't reliably drive (see the test above
      // for why, and for the capture logic's real coverage).
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    // REQ-PLAT-033 (tablet layout follow-up sweep): the filter-preset strip
    // and crop-frame/AppBar actions had no dedicated check at tablet-class
    // widths, including a short-and-wide landscape shape a real tablet in
    // landscape often uses.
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
              MaterialApp(
                localizationsDelegates: L10n.localizationsDelegates,
                supportedLocales: L10n.supportedLocales,
                home: BCImageFilterEditor(
                  bytes: _tinyPng,
                  filename: 'photo.jpg',
                ),
              ),
            );
            await tester.pump(const Duration(milliseconds: 100));

            expect(find.byType(BCImageFilterEditor), findsOneWidget);
            expect(tester.takeException(), isNull);
          },
        );
      }
    });
  });
}
