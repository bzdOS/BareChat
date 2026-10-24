// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-L10N-002 (support_rtl_text_rendering): closes the Android push/pop
// route-transition-direction gap test/barechat/rtl_framework_defaults_test.dart
// proved real — Flutter's own Android default
// (`PredictiveBackPageTransitionsBuilder`, falling back to
// `FadeForwardsPageTransitionsBuilder` for a normal push/pop) never mirrors
// its slide offset under a right-to-left `Directionality`, unlike
// `CupertinoPageTransitionsBuilder` (iOS/macOS), which already does.
//
// `lib/barechat/features/rtl_page_transitions.dart`'s
// `RtlAwarePageTransitionsBuilder` fixes this by reimplementing
// `FadeForwardsPageTransitionsBuilder`'s look with `textDirection` wired
// into every `SlideTransition`, and `lib/config/themes.dart` wires it in for
// `TargetPlatform.android` only. This file exercises that real builder
// directly (not a re-derivation of its source) via the same
// measure-the-actual-on-screen-position technique
// rtl_framework_defaults_test.dart uses for the raw SDK default, plus a
// structural check of the `SlideTransition.textDirection` it wires up, and a
// check that `FluffyThemes.buildTheme` actually wires the builder in for
// Android without disturbing any other platform.
//
// Deliberately NOT covered here, per this requirement's own gap text calling
// this "a real, if narrow, app-code change with its own cross-cutting
// testing burden (it would touch every navigation in the app)": exhaustive
// coverage of every real screen's navigation, and simulating a live
// predictive-back drag gesture (`route.popGestureInProgress`) — that branch
// is deliberately left untouched (delegated straight to the real
// `PredictiveBackPageTransitionsBuilder`, unchanged from Flutter's own
// default), and reproducing a real platform back-gesture drag in a widget
// test would add significant brittleness for a code path this fix does not
// modify.
import 'package:barechat/barechat/features/rtl_page_transitions.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/config/themes.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // covers: REQ-L10N-002
  group(
    'REQ-L10N-002: RtlAwarePageTransitionsBuilder mirrors the Android push transition under RTL',
    () {
      // Same technique as rtl_framework_defaults_test.dart's pushAndMeasureDx:
      // measure the entering page's real on-screen left edge partway through a
      // genuine push, under a given ambient Directionality — but here using
      // an explicit `pageTransitionsTheme` (as `FluffyThemes.buildTheme` now
      // sets) rather than Flutter's bare per-platform default.
      Future<double> pushAndMeasureDx(
        WidgetTester tester,
        TextDirection direction,
        PageTransitionsTheme pageTransitionsTheme,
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
                data: ThemeData(
                  platform: TargetPlatform.android,
                  pageTransitionsTheme: pageTransitionsTheme,
                ),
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

      const fixedTheme = PageTransitionsTheme(
        builders: {TargetPlatform.android: RtlAwarePageTransitionsBuilder()},
      );

      testWidgets(
        'FIXED: the entering page under RTL now sits at the true mirror-image '
        'position of LTR (contrast with rtl_framework_defaults_test.dart\'s '
        'proof that the raw Flutter default does not)',
        (tester) async {
          final ltrDx = await pushAndMeasureDx(
            tester,
            TextDirection.ltr,
            fixedTheme,
          );
          final rtlDx = await pushAndMeasureDx(
            tester,
            TextDirection.rtl,
            fixedTheme,
          );

          expect(
            ltrDx,
            isNot(closeTo(0, 0.5)),
            reason: 'sanity: transition must actually be mid-flight',
          );
          expect(rtlDx, moreOrLessEquals(-ltrDx, epsilon: 0.5));
        },
      );

      testWidgets(
        'no regression: the LTR position under RtlAwarePageTransitionsBuilder '
        'matches Flutter\'s own unmodified Android default (same tween shape, '
        'curve, and duration — only the RTL case changes)',
        (tester) async {
          final fixedLtrDx = await pushAndMeasureDx(
            tester,
            TextDirection.ltr,
            fixedTheme,
          );
          // No `pageTransitionsTheme` override at all: this resolves to
          // Flutter's real default for TargetPlatform.android
          // (PredictiveBackPageTransitionsBuilder -> FadeForwardsPageTransitionsBuilder
          // for a normal, non-gesture push).
          final defaultLtrDx = await pushAndMeasureDx(
            tester,
            TextDirection.ltr,
            const PageTransitionsTheme(),
          );

          expect(fixedLtrDx, moreOrLessEquals(defaultLtrDx, epsilon: 0.5));
        },
      );

      testWidgets(
        'structural: the entering SlideTransition carries textDirection matching ambient Directionality',
        (tester) async {
          await pushAndMeasureDx(tester, TextDirection.rtl, fixedTheme);
          final rtlSlides = tester.widgetList<SlideTransition>(
            find.byType(SlideTransition),
          );
          expect(rtlSlides, isNotEmpty);
          expect(
            rtlSlides.any((w) => w.textDirection == TextDirection.rtl),
            isTrue,
            reason:
                'at least one SlideTransition in the push must be direction-aware under RTL',
          );

          await pushAndMeasureDx(tester, TextDirection.ltr, fixedTheme);
          final ltrSlides = tester.widgetList<SlideTransition>(
            find.byType(SlideTransition),
          );
          expect(ltrSlides, isNotEmpty);
          expect(
            ltrSlides.any((w) => w.textDirection == TextDirection.ltr),
            isTrue,
          );
        },
      );
    },
  );

  // covers: REQ-L10N-002
  group('REQ-L10N-002: RtlAwarePageTransitionsBuilder unit-level behavior', () {
    test(
      'transitionDuration matches FadeForwardsPageTransitionsBuilder (the look it replicates)',
      () {
        const builder = RtlAwarePageTransitionsBuilder();
        expect(
          builder.transitionDuration,
          const Duration(
            milliseconds:
                FadeForwardsPageTransitionsBuilder.kTransitionMilliseconds,
          ),
        );
      },
    );
  });

  // covers: REQ-L10N-002
  group(
    'REQ-L10N-002: FluffyThemes.buildTheme wires RtlAwarePageTransitionsBuilder for Android only',
    () {
      setUp(() async {
        SharedPreferences.setMockInitialValues({});
        await AppSettings.init(loadWebConfigFile: false);
      });

      Future<ThemeData> buildThemeIn(
        WidgetTester tester,
        Brightness brightness,
      ) async {
        ThemeData? result;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) {
                result = FluffyThemes.buildTheme(context, brightness);
                return const SizedBox();
              },
            ),
          ),
        );
        await tester.pump();
        return result!;
      }

      testWidgets('android maps to RtlAwarePageTransitionsBuilder', (
        tester,
      ) async {
        final theme = await buildThemeIn(tester, Brightness.light);
        expect(
          theme.pageTransitionsTheme.builders[TargetPlatform.android],
          isA<RtlAwarePageTransitionsBuilder>(),
        );
      });

      testWidgets(
        'iOS and macOS are untouched (still CupertinoPageTransitionsBuilder)',
        (tester) async {
          final theme = await buildThemeIn(tester, Brightness.light);
          expect(
            theme.pageTransitionsTheme.builders[TargetPlatform.iOS],
            isA<CupertinoPageTransitionsBuilder>(),
          );
          expect(
            theme.pageTransitionsTheme.builders[TargetPlatform.macOS],
            isA<CupertinoPageTransitionsBuilder>(),
          );
        },
      );

      testWidgets(
        'windows and linux are untouched (still ZoomPageTransitionsBuilder)',
        (tester) async {
          final theme = await buildThemeIn(tester, Brightness.light);
          expect(
            theme.pageTransitionsTheme.builders[TargetPlatform.windows],
            isA<ZoomPageTransitionsBuilder>(),
          );
          expect(
            theme.pageTransitionsTheme.builders[TargetPlatform.linux],
            isA<ZoomPageTransitionsBuilder>(),
          );
        },
      );

      testWidgets('holds for both brightnesses (not just light)', (
        tester,
      ) async {
        final theme = await buildThemeIn(tester, Brightness.dark);
        expect(
          theme.pageTransitionsTheme.builders[TargetPlatform.android],
          isA<RtlAwarePageTransitionsBuilder>(),
        );
      });
    },
  );
}
