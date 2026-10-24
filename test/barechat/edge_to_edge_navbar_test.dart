// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// REQ-THEME-028 (#56): exercises the Dart side of the edge-to-edge half of
/// "Transparent navigation bar (Android)" — EdgeToEdgeNavBar.apply, which
/// requests Flutter's built-in `SystemUiMode.edgeToEdge` (via the engine's
/// own `SystemChannels.platform` channel, no custom platform channel of
/// this app's own) whenever the setting is on. Mirrors
/// test/barechat/screen_security_test.dart's technique for its own
/// Android-only, cache-gated, best-effort platform-channel wrapper, and
/// test/barechat/quit_shortcut_test.dart's/bug_report_page_test.dart's
/// precedent for mocking `SystemChannels.platform` itself directly (this
/// call has no dedicated channel to mock instead).
///
/// Proves the two things this pass's own verification asked for: the
/// setting off leaves behavior completely unchanged (no channel call at
/// all, on any platform — a regression guard for
/// "purely additive when off"), and on (Android only) the edge-to-edge mode
/// is actually requested, exactly once per process even if re-applied.
import 'package:barechat/barechat/features/edge_to_edge_navbar.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(EdgeToEdgeNavBar.resetForTest);
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  group('EdgeToEdgeNavBar', () {
    test(
      'setting off: never touches the platform channel at all, on any '
      'platform (purely additive — regression guard for the off state)',
      () async {
        for (final platform in [
          TargetPlatform.android,
          TargetPlatform.iOS,
          TargetPlatform.linux,
          TargetPlatform.macOS,
          TargetPlatform.windows,
        ]) {
          debugDefaultTargetPlatformOverride = platform;
          final calls = <MethodCall>[];
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, (call) async {
                calls.add(call);
                return null;
              });

          await EdgeToEdgeNavBar.apply(false);

          expect(
            calls,
            isEmpty,
            reason: '$platform: off must be a total no-op',
          );
          EdgeToEdgeNavBar.resetForTest();
        }
      },
    );

    test('setting on, Android: requests SystemUiMode.edgeToEdge', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            calls.add(call);
            return null;
          });

      await EdgeToEdgeNavBar.apply(true);

      expect(calls, hasLength(1));
      expect(calls.single.method, 'SystemChrome.setEnabledSystemUIMode');
      expect(calls.single.arguments, SystemUiMode.edgeToEdge.toString());
    });

    test(
      'setting on, Android, applied repeatedly: only requests the mode '
      'once per process (cheap to call on every AppState notification)',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        final calls = <MethodCall>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              calls.add(call);
              return null;
            });

        await EdgeToEdgeNavBar.apply(true);
        await EdgeToEdgeNavBar.apply(true);
        await EdgeToEdgeNavBar.apply(true);

        expect(calls, hasLength(1));
      },
    );

    test(
      'setting on, non-Android: no-ops (SystemUiMode is an Android-only '
      'concept, matching this setting\'s own "(Android)"-scoped label)',
      () async {
        for (final platform in [
          TargetPlatform.iOS,
          TargetPlatform.linux,
          TargetPlatform.macOS,
          TargetPlatform.windows,
        ]) {
          debugDefaultTargetPlatformOverride = platform;
          final calls = <MethodCall>[];
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, (call) async {
                calls.add(call);
                return null;
              });

          await EdgeToEdgeNavBar.apply(true);

          expect(
            calls,
            isEmpty,
            reason: '$platform must not request edge-to-edge',
          );
          EdgeToEdgeNavBar.resetForTest();
        }
      },
    );
  });
}
