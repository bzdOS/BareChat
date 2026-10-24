// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// REQ-PLAT-005 (#3319): exercises the Dart side of the "Window theme"
/// setting — the platform channel contract WindowTheme uses to reach GTK's
/// `gtk-application-prefer-dark-theme` (linux/my_application.cc). The native
/// GTK half isn't reachable from `flutter test`; this locks down the part
/// that is: which platform gets called, with what argument for each of the
/// three dropdown values, and that a missing/throwing native handler never
/// propagates as an exception.
import 'package:barechat/barechat/features/window_theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('im.barechat/window_theme');

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('WindowTheme.apply', () {
    test('"dark" invokes setPreferDark(true) on Linux', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return null;
          });

      await WindowTheme.apply('dark');

      expect(calls, hasLength(1));
      expect(calls.single.method, 'setPreferDark');
      expect(calls.single.arguments, true);
    });

    test(
      '"light" and "system" both invoke setPreferDark(false) on Linux',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        final calls = <MethodCall>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call);
              return null;
            });

        await WindowTheme.apply('light');
        await WindowTheme.apply('system');

        expect(calls, hasLength(2));
        expect(calls[0].arguments, false);
        expect(calls[1].arguments, false);
      },
    );

    test('no-ops on non-Linux platforms', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return null;
          });

      await WindowTheme.apply('dark');

      expect(calls, isEmpty);
    });

    test('a missing/throwing native handler never propagates', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(code: 'unavailable');
          });

      await expectLater(WindowTheme.apply('dark'), completes);
    });
  });
}
