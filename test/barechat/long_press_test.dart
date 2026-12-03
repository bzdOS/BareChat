// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/features/long_press_timeout.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_long_press.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SystemLongPress.resetForTest();
  });

  // covers: REQ-PLAT-020
  group('REQ-PLAT-020: SystemLongPress', () {
    test('defaults to Flutter\'s own kLongPressTimeout', () {
      expect(SystemLongPress.duration, kLongPressTimeout);
    });

    test('init() on a non-Android host is a safe no-op (never throws, '
        'never changes duration)', () async {
      await SystemLongPress.init();
      expect(SystemLongPress.duration, kLongPressTimeout);
    });

    test('fetchAndApply applies a valid value returned over the channel '
        '(the Android happy path — MainActivity.kt\'s '
        'ViewConfiguration.getLongPressTimeout() result)', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('im.barechat/long_press_timeout'),
            (call) async => call.method == 'getLongPressTimeout' ? 900 : null,
          );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('im.barechat/long_press_timeout'),
              null,
            );
      });

      await SystemLongPress.fetchAndApply();
      expect(SystemLongPress.duration, const Duration(milliseconds: 900));
    });

    test('fetchAndApply ignores a bogus (zero/negative) value and keeps the '
        'previous duration', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('im.barechat/long_press_timeout'),
            (call) async => 0,
          );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('im.barechat/long_press_timeout'),
              null,
            );
      });

      await SystemLongPress.fetchAndApply();
      expect(SystemLongPress.duration, kLongPressTimeout);
    });

    test(
      'fetchAndApply never throws when no channel handler exists at all',
      () async {
        await expectLater(SystemLongPress.fetchAndApply(), completes);
        expect(SystemLongPress.duration, kLongPressTimeout);
      },
    );
  });

  // covers: REQ-PLAT-020
  group('REQ-PLAT-020: BCLongPress', () {
    final hapticCalls = <MethodCall>[];

    setUp(() {
      hapticCalls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            hapticCalls.add(call);
            return null;
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    testWidgets('a quick tap fires onTap, not onLongPress', (tester) async {
      var taps = 0;
      var longPresses = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: BCLongPress(
                onTap: () => taps++,
                onLongPress: () => longPresses++,
                child: const SizedBox(width: 100, height: 100),
              ),
            ),
          ),
        ),
      );

      // warnIfMissed: false — the SizedBox itself has no child to paint, so
      // it isn't self-hit-testable; the tap is correctly delivered to (and
      // handled by) the wrapping BCLongPress's RawGestureDetector instead,
      // which every assertion below confirms.
      await tester.tap(find.byType(SizedBox), warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 50));

      expect(taps, 1);
      expect(longPresses, 0);
      expect(
        hapticCalls.where((c) => c.method == 'HapticFeedback.vibrate'),
        isEmpty,
      );
    });

    testWidgets('holding past SystemLongPress.duration fires onLongPress '
        'and plays haptic feedback when the setting is on (default)', (
      tester,
    ) async {
      var longPresses = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: BCLongPress(
                onTap: () {},
                onLongPress: () => longPresses++,
                child: const SizedBox(width: 100, height: 100),
              ),
            ),
          ),
        ),
      );

      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(SizedBox)),
      );
      await tester.pump(
        SystemLongPress.duration + const Duration(milliseconds: 50),
      );
      await gesture.up();

      expect(longPresses, 1);
      expect(
        hapticCalls.any((c) => c.method == 'HapticFeedback.vibrate'),
        isTrue,
        reason: 'hapticFeedback setting defaults to true',
      );
    });

    testWidgets('releasing before SystemLongPress.duration elapses does not '
        'fire onLongPress', (tester) async {
      var taps = 0;
      var longPresses = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: BCLongPress(
                onTap: () => taps++,
                onLongPress: () => longPresses++,
                child: const SizedBox(width: 100, height: 100),
              ),
            ),
          ),
        ),
      );

      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(SizedBox)),
      );
      await tester.pump(
        SystemLongPress.duration - const Duration(milliseconds: 100),
      );
      await gesture.up();
      await tester.pump();

      expect(longPresses, 0);
      expect(
        taps,
        1,
        reason: 'releasing early resolves as a plain tap instead',
      );
    });

    testWidgets('disabling the hapticFeedback setting silences vibration on '
        'long-press (REQ-PLAT-020 iPhone scenario) without disabling the '
        'gesture itself', (tester) async {
      await AppState().setBool(SettingKeys.hapticFeedback, false);
      var longPresses = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: BCLongPress(
                onLongPress: () => longPresses++,
                child: const SizedBox(width: 100, height: 100),
              ),
            ),
          ),
        ),
      );

      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(SizedBox)),
      );
      await tester.pump(
        SystemLongPress.duration + const Duration(milliseconds: 50),
      );
      await gesture.up();

      expect(
        longPresses,
        1,
        reason:
            're-enabling later must still work — the gesture itself is untouched',
      );
      expect(
        hapticCalls.where((c) => c.method == 'HapticFeedback.vibrate'),
        isEmpty,
      );
    });

    testWidgets(
      'a custom (longer) SystemLongPress.duration is actually honored '
      '— the exact Android accessibility scenario this requirement is about',
      (tester) async {
        // Simulate an Android user who set a longer "Touch and hold delay" in
        // system accessibility settings.
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('im.barechat/long_press_timeout'),
              (call) async => 1500,
            );
        await SystemLongPress.fetchAndApply();
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(
                const MethodChannel('im.barechat/long_press_timeout'),
                null,
              );
        });
        expect(SystemLongPress.duration, const Duration(milliseconds: 1500));

        var longPresses = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: BCLongPress(
                  onLongPress: () => longPresses++,
                  child: const SizedBox(width: 100, height: 100),
                ),
              ),
            ),
          ),
        );

        // Held past Flutter's own default (500ms) but short of the
        // configured 1500ms — must NOT have fired yet.
        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(SizedBox)),
        );
        await tester.pump(const Duration(milliseconds: 700));
        expect(
          longPresses,
          0,
          reason:
              'must wait for the configured 1500ms delay, not Flutter\'s default 500ms',
        );

        // Now cross the configured threshold.
        await tester.pump(const Duration(milliseconds: 900));
        expect(longPresses, 1);

        await gesture.up();
      },
    );
  });
}
