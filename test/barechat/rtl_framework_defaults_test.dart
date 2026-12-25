// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-L10N-002 (support_rtl_text_rendering): this file closes the two
// specific "believed correct but never independently tested" claims named
// in that requirement's audit gap —
// that the AppBar back button's arrow mirrors under RTL, and that a pushed
// route's slide-in transition mirrors under RTL. Both were previously only
// argued from "no app code overrides Flutter's framework default, so the
// framework default (assumed correct) must apply" — never actually
// exercised by a test. grepped lib/ fresh for this file too: no
// `AppBar(leading: ...)` supplying a custom back icon, no
// `pageTransitionsTheme` override anywhere except
// lib/barechat/features/motion_prefs.dart's *reduced-motion*
// NoAnimationPageTransitionsTheme (opt-in, swapped in only when the
// "reduce motion" setting is on — see lib/widgets/fluffy_chat_app.dart:57-67
// — irrelevant to this requirement's default-motion claim), and
// lib/config/routes.dart's real routes all use plain `MaterialPage(child:
// ...)` with no per-route transition override either. So both claims are
// really about Flutter SDK (3.44.8) default behavior, not BareChat code —
// which is exactly why a real test, not another code-reading pass, is
// what's missing.
//
// (1) AppBar back button: PROVEN correct. `the back arrow` carries
// `matchTextDirection: true` (flutter/src/material/icons.dart) and
// `Icon.build` (flutter/src/widgets/icon.dart) wraps it in a horizontal-flip
// `Transform` precisely when ambient `Directionality` is rtl — verified
// below three independent ways: a golden-image regression pair, a same-run
// pixel-level "the RTL capture is a true horizontal mirror of the LTR
// capture" comparison (stronger than either golden alone, since it doesn't
// depend on a human eyeballing two PNGs), and a structural check of the
// actual `Transform` matrix Flutter inserts.
//
// (2) Pushed-route slide transition: genuinely mixed, and the old "believed
// correct" framing turns out to be too optimistic for BareChat's most
// widely used platform. A literal animated-transition golden (pixel-diffing
// a mid-animation frame) would be brittle across environments/fonts, so —
// per this requirement's own guidance — this instead measures the real,
// on-screen position of the entering page at a fixed point in the real
// transition, under both TargetPlatform.iOS and TargetPlatform.android
// (the two platforms BareChat ships that actually have a horizontal slide
// component at all — TargetPlatform.linux/windows default to
// ZoomPageTransitionsBuilder, a pure scale+fade with no lateral offset,
// so there is no "edge" for that one to mirror or fail to mirror in the
// first place). Both routes below are built with plain `MaterialPageRoute`
// under a raw `Navigator`, not go_router — confirmed equivalent by reading
// flutter/src/material/page.dart: go_router's `MaterialPage` resolves to
// `_PageBasedMaterialPageRoute`, which mixes in the same
// `MaterialRouteTransitionMixin` as `MaterialPageRoute` and reaches the
// exact same `Theme.of(context).pageTransitionsTheme.builders[platform]`
// lookup — so this is a faithful stand-in for routes.dart's real
// `GoRoute(pageBuilder: (context, state) => MaterialPage(child: ...))`
// pattern, not a simplified approximation of it.
//   - iOS/macOS (CupertinoPageTransitionsBuilder): PROVEN correct.
//     flutter/src/cupertino/route.dart reads `Directionality.of(context)`
//     directly and negates its slide offset for rtl — confirmed here by a
//     real measured mirror-image position, not by re-reading that source.
//   - Android (PredictiveBackPageTransitionsBuilder, the raw Flutter SDK's
//     own default, and still `flutter test`'s actual default absent any
//     override — see flutter/src/foundation/_platform_io.dart forcing
//     TargetPlatform.android under FLUTTER_TEST unless overridden): PROVEN
//     to *not* mirror. For a normal push (not an in-progress predictive-back
//     drag gesture), PredictiveBackPageTransitionsBuilder falls back to
//     FadeForwardsPageTransitionsBuilder
//     (flutter/src/material/predictive_back_page_transitions_builder.dart),
//     whose entering-page SlideTransition
//     (flutter/src/material/page_transitions_theme.dart's
//     `_FadeForwardsPageTransition._forwardTranslationTween`) never sets
//     `SlideTransition.textDirection` — so per
//     flutter/src/widgets/transitions.dart's `SlideTransition.build`, the
//     offset is applied in raw canvas coordinates, identical regardless of
//     ambient Directionality. This was a genuine, previously-unproven-either-
//     way gap this pass surfaced, not merely an "unverified assumption" —
//     see this file's closing test and the audit entry's updated gap text.
//     UPDATE (later pass): this raw-SDK-default gap is now fixed at the app
//     level. `lib/barechat/features/rtl_page_transitions.dart`'s
//     `RtlAwarePageTransitionsBuilder` reimplements
//     FadeForwardsPageTransitionsBuilder's look with `textDirection` wired
//     into every SlideTransition, and `lib/config/themes.dart`'s
//     `FluffyThemes.buildTheme` now wires it in for `TargetPlatform.android`
//     specifically — so a *real BareChat build* no longer exhibits this bug
//     (see test/barechat/rtl_page_transitions_test.dart, which proves the
//     real fixed builder mirrors correctly). The closing test below is
//     deliberately left as-is and still passes: it intentionally measures
//     the bare, un-overridden Flutter SDK default (`ThemeData(platform:
//     ...)` with no `pageTransitionsTheme`), not `FluffyThemes.buildTheme`,
//     so it continues to document upstream Flutter's own default behavior
//     for its own sake (e.g. to catch it if a future Flutter version fixes
//     this upstream too) rather than BareChat's actual current behavior.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // covers: REQ-L10N-002
  group('REQ-L10N-002: AppBar back button mirrors under RTL', () {
    // A pushed second screen with an AppBar and no explicit `leading:` gets
    // Flutter's own automatic back button — the same mechanism every real
    // BareChat screen with an AppBar relies on (grepped lib/ for any
    // `AppBar(...leading:...)` supplying a custom back control: none found).
    Future<GlobalKey> pumpPushedScreen(
      WidgetTester tester,
      TextDirection direction,
    ) async {
      await tester.binding.setSurfaceSize(const Size(200, 120));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final boundaryKey = GlobalKey();
      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: const Scaffold(body: SizedBox.shrink()),
        ),
      );
      navKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => Directionality(
            textDirection: direction,
            child: RepaintBoundary(
              key: boundaryKey,
              child: Scaffold(appBar: AppBar(title: const Text('Room'))),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return boundaryKey;
    }

    Future<Uint8List> capturePixels(WidgetTester tester, GlobalKey key) async {
      late Uint8List bytes;
      await tester.runAsync(() async {
        // Same known-hard toImage()/toByteData() + widget-test frame
        // scheduler interaction documented in emoji_color_rendering_test.dart
        // — runAsync() sidesteps it.
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 1.0);
        final byteData = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        bytes = byteData!.buffer.asUint8List();
      });
      return bytes;
    }

    testWidgets(
      'the RTL capture is a genuine pixel-exact horizontal mirror image of the LTR capture, not just a plausible-looking different icon',
      (tester) async {
        final ltrKey = await pumpPushedScreen(tester, TextDirection.ltr);
        final ltrBytes = await capturePixels(tester, ltrKey);

        final rtlKey = await pumpPushedScreen(tester, TextDirection.rtl);
        final rtlBytes = await capturePixels(tester, rtlKey);

        const width = 200;
        const height = 120;
        const bpp = 4; // RGBA
        expect(ltrBytes.length, width * height * bpp);
        expect(rtlBytes.length, ltrBytes.length);

        // Flip the LTR capture horizontally, row by row, and require it to
        // be pixel-identical to the real RTL capture — this is the
        // strongest available proof that the two really are mirror images
        // of each other (vs. e.g. both merely being "a back arrow" without
        // actually being reflections), since both renders are deterministic
        // vector glyph rasterization at the same size/DPI.
        final flippedLtr = Uint8List(ltrBytes.length);
        for (var y = 0; y < height; y++) {
          for (var x = 0; x < width; x++) {
            final srcOffset = (y * width + x) * bpp;
            final dstOffset = (y * width + (width - 1 - x)) * bpp;
            for (var c = 0; c < bpp; c++) {
              flippedLtr[dstOffset + c] = ltrBytes[srcOffset + c];
            }
          }
        }
        expect(flippedLtr, equals(rtlBytes));

        // Sanity: rule out the vacuous case of two identical *blank*
        // captures (e.g. a regression where the icon silently stopped
        // rendering at all would otherwise still "match" as two blank
        // images and both prior assertions would pass for the wrong
        // reason).
        final bg = ltrBytes.sublist(0, 3);
        var nonBackgroundPixels = 0;
        for (var i = 0; i < ltrBytes.length; i += bpp) {
          if (ltrBytes[i] != bg[0] ||
              ltrBytes[i + 1] != bg[1] ||
              ltrBytes[i + 2] != bg[2]) {
            nonBackgroundPixels++;
          }
        }
        expect(nonBackgroundPixels, greaterThan(50));
      },
    );

    testWidgets(
      'matches checked-in golden references (regression guard for both directions)',
      (tester) async {
        final ltrKey = await pumpPushedScreen(tester, TextDirection.ltr);
        await expectLater(
          find.byKey(ltrKey),
          matchesGoldenFile('goldens/appbar_back_button_ltr.png'),
        );

        final rtlKey = await pumpPushedScreen(tester, TextDirection.rtl);
        await expectLater(
          find.byKey(rtlKey),
          matchesGoldenFile('goldens/appbar_back_button_rtl.png'),
        );
      },
    );

    testWidgets(
      'structural check: Icon.build only inserts its horizontal-flip Transform under RTL',
      (tester) async {
        await pumpPushedScreen(tester, TextDirection.ltr);
        // The flip Transform, when present, is built *inside* Icon.build as
        // a wrapper around its internal RichText glyph — i.e. a descendant
        // of the Icon widget, not an ancestor of it.
        final ltrFlipTransforms = tester.widgetList<Transform>(
          find.descendant(
            of: find.byType(BackButtonIcon),
            matching: find.byType(Transform),
          ),
        );
        expect(
          ltrFlipTransforms,
          isEmpty,
          reason: 'LTR: Icon.build adds no flip Transform at all',
        );

        await pumpPushedScreen(tester, TextDirection.rtl);
        final rtlFlipTransform = tester.widget<Transform>(
          find
              .descendant(
                of: find.byType(BackButtonIcon),
                matching: find.byType(Transform),
              )
              .first,
        );
        final m = rtlFlipTransform.transform.storage;
        expect(
          m[0],
          -1.0,
          reason: 'horizontal scale must be flipped under RTL',
        );
        expect(m[5], 1.0, reason: 'vertical scale must be unchanged');
      },
    );
  });

  // covers: REQ-L10N-002
  group('REQ-L10N-002: pushed-route slide-transition direction', () {
    // Measures the entering page's real on-screen left edge partway through
    // its push transition, under the given ambient Directionality and
    // Theme.platform — i.e. genuine runtime behavior of whichever
    // PageTransitionsBuilder that platform's default PageTransitionsTheme
    // resolves to (see this file's header comment), not a re-derivation of
    // its source.
    Future<double> pushAndMeasureDx(
      WidgetTester tester,
      TextDirection direction,
      TargetPlatform platform,
    ) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final navKey = GlobalKey<NavigatorState>();
      final markerKey = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: direction,
          child: MediaQuery(
            data: const MediaQueryData(size: Size(400, 800)),
            child: Theme(
              // No BareChat ThemeData override touches `platform` or
              // `pageTransitionsTheme` for normal (non-reduced-motion)
              // navigation — see this file's header comment — so this
              // ThemeData(platform: platform) reproduces exactly what
              // `Theme.of(context).pageTransitionsTheme.builders[platform]`
              // resolves to for a real BareChat build on that platform.
              data: ThemeData(platform: platform),
              child: Navigator(
                key: navKey,
                onGenerateRoute: (settings) => MaterialPageRoute<void>(
                  builder: (_) => const ColoredBox(color: Colors.white),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      navKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => ColoredBox(
            key: markerKey,
            color: Colors.blue,
            child: const SizedBox.expand(),
          ),
        ),
      );
      await tester.pump(); // start the transition
      await tester.pump(const Duration(milliseconds: 150)); // partway through
      return tester.getTopLeft(find.byKey(markerKey)).dx;
    }

    testWidgets(
      'iOS (CupertinoPageTransitionsBuilder): the entering page under RTL sits at the true mirror-image position of LTR',
      (tester) async {
        final ltrDx = await pushAndMeasureDx(
          tester,
          TextDirection.ltr,
          TargetPlatform.iOS,
        );
        final rtlDx = await pushAndMeasureDx(
          tester,
          TextDirection.rtl,
          TargetPlatform.iOS,
        );

        expect(
          ltrDx,
          isNot(closeTo(0, 0.5)),
          reason: 'sanity: transition must actually be mid-flight',
        );
        // CupertinoPageTransitionsBuilder reads Directionality.of(context)
        // and negates its offset for rtl (flutter/src/cupertino/route.dart)
        // — proven here as a real measured mirror image, matching this
        // file's header comment's claim (1).
        expect(rtlDx, moreOrLessEquals(-ltrDx, epsilon: 0.5));
      },
    );

    testWidgets(
      'Android (the raw, un-overridden Flutter SDK default): the entering page sits at the IDENTICAL position under LTR and RTL — proven, not merely unverified',
      (tester) async {
        final ltrDx = await pushAndMeasureDx(
          tester,
          TextDirection.ltr,
          TargetPlatform.android,
        );
        final rtlDx = await pushAndMeasureDx(
          tester,
          TextDirection.rtl,
          TargetPlatform.android,
        );

        expect(
          ltrDx,
          isNot(closeTo(0, 0.5)),
          reason: 'sanity: transition must actually be mid-flight',
        );
        // This is the header comment's claim (2) counter-finding: Android's
        // raw SDK default push transition
        // (PredictiveBackPageTransitionsBuilder's non-gesture fallback,
        // FadeForwardsPageTransitionsBuilder) never sets
        // SlideTransition.textDirection, so its offset is applied in raw
        // canvas coordinates — identical regardless of ambient
        // Directionality. Encoded here as an explicit, intentional
        // characterization of the bare Flutter SDK's own behavior when no
        // `pageTransitionsTheme` override is supplied (still true, and still
        // this file's point — it deliberately does NOT build its ThemeData
        // via `FluffyThemes.buildTheme`, so it is unaffected by that
        // function's own fix). This assertion should stay expecting the
        // identical/non-mirrored position unless a future Flutter version
        // fixes this upstream — it is intentionally NOT the same claim as
        // "a real BareChat build mirrors correctly", which is now true and
        // covered separately by test/barechat/rtl_page_transitions_test.dart
        // (see lib/barechat/features/rtl_page_transitions.dart and this
        // file's header comment's "UPDATE" note).
        expect(rtlDx, moreOrLessEquals(ltrDx, epsilon: 0.5));
      },
    );
  });
}
