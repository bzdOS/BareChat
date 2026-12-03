// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/features/motion_prefs.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // covers: REQ-PLAT-038
  group('REQ-PLAT-038: reduceMotionOf', () {
    testWidgets('reflects MediaQuery.disableAnimations = true', (tester) async {
      bool? seen;
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Builder(
            builder: (context) {
              seen = reduceMotionOf(context);
              return const SizedBox();
            },
          ),
        ),
      );
      expect(seen, isTrue);
    });

    testWidgets('reflects MediaQuery.disableAnimations = false', (
      tester,
    ) async {
      bool? seen;
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: false),
          child: Builder(
            builder: (context) {
              seen = reduceMotionOf(context);
              return const SizedBox();
            },
          ),
        ),
      );
      expect(seen, isFalse);
    });
  });

  // covers: REQ-PLAT-038
  group('REQ-PLAT-038: NoAnimationPageTransitionsBuilder', () {
    testWidgets('shows the incoming route\'s child as-is, with no wrapping '
        'transition widget around it', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            pageTransitionsTheme: noAnimationPageTransitionsTheme,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                return ElevatedButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const Scaffold(body: Text('second page')),
                    ),
                  ),
                  child: const Text('go'),
                );
              },
            ),
          ),
        ),
      );

      await tester.tap(find.text('go'));
      // With a real (animated) transitions theme this would need to pump
      // through the transition's own duration before settling; with
      // NoAnimationPageTransitionsBuilder there's no animation to wait out,
      // so pumpAndSettle completes immediately either way — the actual
      // proof this builder works is the *absence* of a transition widget,
      // asserted below.
      await tester.pumpAndSettle();

      expect(find.text('second page'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) => w is SlideTransition || w is FadeTransition,
        ),
        findsNothing,
        reason:
            'NoAnimationPageTransitionsBuilder must not wrap the route in any transition widget',
      );
    });

    test('every TargetPlatform maps to NoAnimationPageTransitionsBuilder', () {
      for (final platform in TargetPlatform.values) {
        expect(
          noAnimationPageTransitionsTheme.builders[platform],
          isA<NoAnimationPageTransitionsBuilder>(),
          reason:
              '$platform should show routes instantly when reduce motion is on',
        );
      }
    });
  });

  // REQ-THEME-015: the in-app "Reduce animations" setting
  // (theme_settings.dart's `_setReduceAnimations`, AppState key
  // `reduceAnimations`) previously had no effect anywhere — every animated
  // surface in the app only ever checked the OS-level
  // MediaQuery.disableAnimations signal via reduceMotionOf, never this
  // setting. reduceMotionOf now ORs both in, so every one of its existing
  // call sites (page transitions, image_preview.dart zoom/pan, the
  // typing-dots/scroll-duration logic in chat_view.dart/message_bubble.dart)
  // responds to the in-app toggle too, without needing to touch each call
  // site individually.
  // covers: REQ-THEME-015
  group(
    'REQ-THEME-015: reduceMotionOf also honors AppState reduceAnimations',
    () {
      setUp(() {
        SharedPreferences.setMockInitialValues({});
      });

      Future<bool> pumpAndRead(
        WidgetTester tester, {
        required bool disableAnimations,
      }) async {
        bool? seen;
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(disableAnimations: disableAnimations),
            child: Builder(
              builder: (context) {
                seen = reduceMotionOf(context);
                return const SizedBox();
              },
            ),
          ),
        );
        return seen!;
      }

      testWidgets('AppState reduceAnimations=true drives reduceMotionOf even '
          'when the OS-level setting is off', (tester) async {
        await AppState().setBool(SettingKeys.reduceAnimations, true);
        addTearDown(() => AppState().setBool(SettingKeys.reduceAnimations, false));

        expect(await pumpAndRead(tester, disableAnimations: false), isTrue);
      });

      testWidgets('OS-level disableAnimations=true still wins on its own '
          '(pre-existing behavior unaffected) when the in-app setting is off', (
        tester,
      ) async {
        await AppState().setBool(SettingKeys.reduceAnimations, false);

        expect(await pumpAndRead(tester, disableAnimations: true), isTrue);
      });

      testWidgets('both signals off => reduceMotionOf is false', (
        tester,
      ) async {
        await AppState().setBool(SettingKeys.reduceAnimations, false);

        expect(await pumpAndRead(tester, disableAnimations: false), isFalse);
      });
    },
  );
}
