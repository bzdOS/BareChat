// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// REQ-PLAT-005 (#3319 remainder): exercises the Dart side of the
/// "Auto-hide title bar" setting — the platform channel contract
/// AutoHideTitlebar uses to reach GTK's header-bar-visibility/
/// window-decoration toggle (linux/my_application.cc). The native GTK half
/// isn't reachable from `flutter test`; this locks down the part that is:
/// which platform gets called, with what argument, and that a
/// missing/throwing native handler never propagates. Mirrors
/// test/barechat/window_theme_test.dart's structure for the sibling
/// setting.
import 'package:barechat/barechat/features/auto_hide_titlebar.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('im.barechat/auto_hide_titlebar');

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('AutoHideTitlebar.apply', () {
    test('true invokes setEnabled(true) on Linux', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return null;
          });

      await AutoHideTitlebar.apply(true);

      expect(calls, hasLength(1));
      expect(calls.single.method, 'setEnabled');
      expect(calls.single.arguments, true);
    });

    test('false invokes setEnabled(false) on Linux', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return null;
          });

      await AutoHideTitlebar.apply(false);

      expect(calls, hasLength(1));
      expect(calls.single.arguments, false);
    });

    test('no-ops on non-Linux platforms', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return null;
          });

      await AutoHideTitlebar.apply(true);

      expect(calls, isEmpty);
    });

    test('a missing/throwing native handler never propagates', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(code: 'unavailable');
          });

      await expectLater(AutoHideTitlebar.apply(true), completes);
    });
  });
}
