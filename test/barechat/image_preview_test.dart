// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/ui/image_preview.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // covers: REQ-MEDIA-004
  group('BCImagePreview tap-to-close (REQ-MEDIA-004)', () {
    testWidgets('tapping the viewer background pops the route', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  child: const Text('open'),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const BCImagePreview(
                        imageUrl: 'https://example.invalid/photo.jpg',
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      // Localizations gates the whole subtree on L10n's deferred load
      // resolving — settle once before interacting so 'open' has actually
      // rendered.
      await tester.pumpAndSettle();

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byType(BCImagePreview), findsOneWidget);

      // Tap the viewer itself (its InteractiveViewer/background area, not
      // an AppBar action button) — this must close it, per FC #79, without
      // requiring the explicit AppBar back arrow.
      //
      // REQ-CHAT-026: now that the same GestureDetector also wires
      // onDoubleTap (zoom), Flutter's tap disambiguation holds the single
      // tap for up to kDoubleTapTimeout before firing it (waiting to see
      // whether a second tap arrives) — standard behavior any time both
      // gestures are wired on one detector, and the same tradeoff apps
      // like Google Photos/Instagram make. pumpAndSettle() alone doesn't
      // drive that pending timer (nothing is animating yet), so advance
      // past it explicitly first.
      await tester.tap(find.byType(BCImagePreview));
      await tester.pump(kDoubleTapTimeout + const Duration(milliseconds: 50));
      await tester.pumpAndSettle();

      expect(find.byType(BCImagePreview), findsNothing);
      expect(find.text('open'), findsOneWidget);
    });

    testWidgets('the zoom/save/copy AppBar actions still work alongside the '
        'background tap (a tap on them must not also close the viewer via '
        'the background GestureDetector)', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCImagePreview(
            imageUrl: 'https://example.invalid/photo.jpg',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Zoom in'));
      await tester.pump();

      // Still open — an AppBar action tap must not be interpreted as a
      // background tap-to-close.
      expect(find.byType(BCImagePreview), findsOneWidget);
    });
  });

  // covers: REQ-PLAT-038
  group('REQ-PLAT-038: zoom buttons honor the reduce-motion preference', () {
    Matrix4 currentTransform(WidgetTester tester) => tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer))
        .transformationController!
        .value;

    testWidgets('with motion enabled, a bare pump (zero elapsed time) has '
        'not reached the target zoom yet — the 200ms animation is still in '
        'flight', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCImagePreview(
            imageUrl: 'https://example.invalid/photo.jpg',
          ),
        ),
      );
      await tester.pumpAndSettle();
      final before = currentTransform(tester).clone();

      await tester.tap(find.byTooltip('Zoom in'));
      // Zero-duration pump: process the tap's setState, but let no
      // animation time elapse.
      await tester.pump();

      expect(
        currentTransform(tester),
        before,
        reason: 'the zoom animation should not have completed after 0ms',
      );

      // Sanity check it does eventually reach a different transform once
      // the animation is allowed to run — otherwise the equality above
      // would trivially (and wrongly) pass because zooming never works at
      // all.
      await tester.pumpAndSettle();
      expect(currentTransform(tester), isNot(before));
    });

    testWidgets('with reduce-motion on, a single bare pump already shows the '
        'target zoom — the AnimationController run is skipped entirely, not '
        'merely shortened', (tester) async {
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: const BCImagePreview(
              imageUrl: 'https://example.invalid/photo.jpg',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final before = currentTransform(tester).clone();

      await tester.tap(find.byTooltip('Zoom in'));
      await tester.pump();

      expect(
        currentTransform(tester),
        isNot(before),
        reason:
            'reduce motion should apply the target zoom immediately, '
            'not wait out the (skipped) animation',
      );

      // Confirms this is genuinely a snap-to-target, not just a much faster
      // animation: pumping further should not change it any further.
      final afterOnePump = currentTransform(tester).clone();
      await tester.pumpAndSettle();
      expect(currentTransform(tester), afterOnePump);
    });
  });

  // REQ-CHAT-026 (#665/#1559/#2242): "Double-tap a landscape image ... and
  // verify zoom-in animation" — previously the viewer only ever zoomed via
  // the AppBar +/- buttons or pinch; there was no onDoubleTap anywhere.
  // covers: REQ-CHAT-026
  group('BCImagePreview double-tap-to-zoom (REQ-CHAT-026)', () {
    double scaleOf(WidgetTester tester) => tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer))
        .transformationController!
        .value
        .getMaxScaleOnAxis();

    Future<void> doubleTap(WidgetTester tester, Finder target) async {
      await tester.tap(target);
      // Comfortably inside kDoubleTapTimeout (300ms) and past
      // kDoubleTapMinTime (40ms) so this reliably registers as one
      // double-tap, not two independent single taps.
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(target, warnIfMissed: false);
    }

    testWidgets(
      'double-tapping the image zooms in (animated), and does not close the viewer',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: const BCImagePreview(
              imageUrl: 'https://example.invalid/photo.jpg',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(scaleOf(tester), 1.0);

        await doubleTap(tester, find.byType(BCImagePreview));
        // Let the 200ms zoom tween run to completion.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        expect(
          find.byType(BCImagePreview),
          findsOneWidget,
          reason:
              'a double-tap must zoom in, not close the viewer like a single tap does',
        );
        expect(scaleOf(tester), greaterThan(1.5));
      },
    );

    testWidgets(
      'double-tapping again while already zoomed in resets back to 1.0x',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: const BCImagePreview(
              imageUrl: 'https://example.invalid/photo.jpg',
            ),
          ),
        );
        await tester.pumpAndSettle();

        await doubleTap(tester, find.byType(BCImagePreview));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(scaleOf(tester), greaterThan(1.5));

        await doubleTap(tester, find.byType(BCImagePreview));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(scaleOf(tester), closeTo(1.0, 0.01));
      },
    );

    testWidgets(
      'opening the viewer with initialZoom animates straight into a zoomed-in view, '
      'with no double-tap needed — the "double-tap a thumbnail in the timeline" entry point',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: const BCImagePreview(
              imageUrl: 'https://example.invalid/photo.jpg',
              initialZoom: true,
            ),
          ),
        );
        await tester
            .pumpAndSettle(); // resolve L10n's deferred load before the widget builds
        await tester
            .pump(); // build + the addPostFrameCallback that kicks off the zoom
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        expect(scaleOf(tester), greaterThan(1.5));
      },
    );

    testWidgets(
      'without initialZoom, opening the viewer stays at 1.0x (no unwanted auto-zoom)',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: const BCImagePreview(
              imageUrl: 'https://example.invalid/photo.jpg',
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 250));
        expect(scaleOf(tester), 1.0);
      },
    );
  });

  // REQ-PLAT-033 (tablet layout follow-up sweep): the AppBar's zoom/save/copy
  // action row and the InteractiveViewer body previously had no dedicated
  // check at tablet-class widths/aspect ratios — including the "short and
  // wide" landscape shape a real tablet often uses, which squeezes vertical
  // space more than any phone size this file already covers.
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
              home: const BCImagePreview(
                imageUrl: 'https://example.invalid/photo.jpg',
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.byType(BCImagePreview), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  });
}
