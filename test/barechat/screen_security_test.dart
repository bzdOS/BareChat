// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// REQ-THEME-017 (FC #2453): exercises the Dart side of the "hide app
/// content in recents" feature — the platform channel contract
/// ScreenSecurity uses to reach Android's FLAG_SECURE (MainActivity.kt).
/// The native Kotlin/Swift halves aren't reachable from `flutter test`;
/// this locks down the part that is: which platforms get called, with
/// what arguments, and that repeated calls with an unchanged value don't
/// spam the channel.
import 'package:barechat/barechat/features/screen_security.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('im.barechat/security');

  setUp(ScreenSecurity.resetForTest);
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  // covers: REQ-THEME-017
  group('ScreenSecurity', () {
    test('invokes setSecureFlag with the requested value on Android', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return null;
          });

      await ScreenSecurity.apply(true);

      expect(calls, hasLength(1));
      expect(calls.single.method, 'setSecureFlag');
      expect(calls.single.arguments, true);
    });

    test('skips the channel call once the value is already applied', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return null;
          });

      await ScreenSecurity.apply(true);
      await ScreenSecurity.apply(true);
      expect(calls, hasLength(1));

      await ScreenSecurity.apply(false);
      expect(calls, hasLength(2));
      expect(calls.last.arguments, false);
    });

    test('no-ops on non-Android platforms', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return null;
          });

      await ScreenSecurity.apply(true);

      expect(calls, isEmpty);
    });
  });
}
