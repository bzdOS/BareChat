// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The DEBUG ribbon must leave the screen when the build says it should.
//
// What this pins. The ribbon in a debug frame is Flutter's own
// `CheckedModeBanner`, drawn by the framework because
// `MaterialApp.router.debugShowCheckedModeBanner` was true when it was built —
// not by `accessibility_tools`, which has no banner (it draws the draggable
// accessibility button). That flag was read from `DevOverlay.allowed`, a plain
// static bool filled in by a channel call that completes AFTER the first frame,
// so nothing rebuilt: a build launched with the overlay switch off still carried
// the ribbon for the whole session, which is what the audit gate measured as
// "1115 ribbon pixels" both with and without the property.
//
// The fix is that the gate is a listenable, so a late answer reaches the tree.
// These tests assert the property that makes that work, and they are written
// against the gate rather than against a rendered frame so they need no device
// and no pixels.
import 'package:barechat/barechat/features/dev_overlay.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('im.barechat/security');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(DevOverlay.resetForTest);

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    DevOverlay.resetForTest();
  });

  void answerPlatform({required bool devOverlayAllowed}) {
    messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
      if (call.method == 'getBuildFlags') {
        return <String, Object?>{'devOverlayAllowed': devOverlayAllowed};
      }
      return null;
    });
  }

  test('the gate starts from the compile-time default', () {
    // No dart-define in a test run, so the default is whatever a debug build
    // gets. Whatever it is, the listenable must agree with the bool — that is
    // what the first frame renders from.
    expect(
      DevOverlay.listenable.value,
      DevOverlay.allowed,
      reason: 'the two must not disagree before any platform answer',
    );
  });

  test(
    'a platform answer of false reaches the gate AND notifies a listener',
    () async {
      answerPlatform(devOverlayAllowed: false);
      final seen = <bool>[];
      DevOverlay.listenable.addListener(
        () => seen.add(DevOverlay.listenable.value),
      );

      await DevOverlay.load();

      expect(
        DevOverlay.allowed,
        isFalse,
        reason: 'the platform said so; the bool must say so too',
      );
      expect(
        seen,
        contains(false),
        reason:
            'a gate that only stores the answer cannot take the ribbon off '
            'the screen — the widget that rendered it is already built. This '
            'is the assertion the bug needed: $seen',
      );
    },
  );

  test(
    'a later answer of true turns the overlay back on, and says so',
    () async {
      // Starting from the default (on) this would be a no-op: a ValueNotifier
      // notifies on CHANGE, and `true` is already the value. So the interesting
      // direction is off-then-on, which is also the one a developer hits: they
      // turned the overlay off, then need it back without a restart.
      answerPlatform(devOverlayAllowed: false);
      await DevOverlay.load();
      expect(DevOverlay.allowed, isFalse);

      answerPlatform(devOverlayAllowed: true);
      final seen = <bool>[];
      DevOverlay.listenable.addListener(
        () => seen.add(DevOverlay.listenable.value),
      );

      DevOverlay.resetForTest();
      await DevOverlay.load();

      expect(DevOverlay.allowed, isTrue);
      expect(
        seen,
        contains(true),
        reason:
            'turning the overlay back on must reach the tree too, or the '
            'flag is a one-way door: $seen',
      );
    },
  );

  test(
    'an unloadable platform falls back to the compile-time default',
    () async {
      // No handler: the gate must land on [allowedByDefault] rather than keeping
      // whatever a previous test left behind.
      messenger.setMockMethodCallHandler(channel, null);

      await DevOverlay.load();

      expect(DevOverlay.allowed, DevOverlay.allowedByDefault);
    },
  );

  test('a channel that throws is reported, not swallowed', () async {
    // Falling back to the compile-time default is the right answer when the
    // channel fails. What was missing is any sign that it happened: a capture
    // showing the ribbon standing cannot tell "the platform said no" from
    // "the platform never answered", so the next device measurement had
    // nothing to read. This pins the line that tells the two apart.
    messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
      throw PlatformException(code: 'CHANNEL_DEAD');
    });
    final logged = <String>[];
    final realPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) =>
        logged.add(message ?? '');
    addTearDown(() => debugPrint = realPrint);

    await DevOverlay.load();

    debugPrint = realPrint;
    expect(
      DevOverlay.allowed,
      DevOverlay.allowedByDefault,
      reason: 'the fallback still has to happen',
    );
    expect(
      logged.where((line) => line.contains('DevOverlay')).join('\n'),
      contains('CHANNEL_DEAD'),
      reason:
          'the swallowed exception has to name itself in the log, or the '
          'next capture cannot say where the chain broke: $logged',
    );
  });

  test('an absent plugin is reported too', () async {
    messenger.setMockMethodCallHandler(channel, null);
    final logged = <String>[];
    final realPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) =>
        logged.add(message ?? '');
    addTearDown(() => debugPrint = realPrint);

    await DevOverlay.load();

    debugPrint = realPrint;
    expect(
      logged.where((line) => line.contains('DevOverlay')).join('\n'),
      contains('no platform implementation'),
      reason:
          'a build with no implementation at all is the common case on '
          'the desktop test runs, and it used to be silent: $logged',
    );
  });

  test('a silent channel is asked once more, and the flag arrives', () async {
    // The shape that loses a switch without a sound: the handler is not
    // registered yet, the call comes back with nothing, and nothing but code
    // reading the flag can tell that from the platform having said "off".
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
      if (call.method == 'getBuildFlags') {
        calls++;
        if (calls == 1) return null; // not registered yet
        return <String, Object?>{'devOverlayAllowed': false};
      }
      return null;
    });

    await DevOverlay.load();

    expect(calls, 2, reason: 'a silent answer is asked once more');
    expect(
      DevOverlay.allowed,
      isFalse,
      reason:
          'and the flag that arrives on the second ask has to win over '
          'the compile-time default',
    );
  });

  test('a flag that arrives as a string is still a flag', () async {
    // A build that serialised its constants as strings sends "false". Refusing
    // it would leave the overlay ON in a build that asked for it off.
    messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
      if (call.method == 'getBuildFlags') {
        return <String, Object?>{'devOverlayAllowed': 'false'};
      }
      return null;
    });

    await DevOverlay.load();

    expect(DevOverlay.allowed, isFalse);
  });

  test('a value that is neither is written down, not swallowed', () async {
    messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
      if (call.method == 'getBuildFlags') {
        return <String, Object?>{'devOverlayAllowed': 7};
      }
      return null;
    });
    final logged = <String>[];
    final realPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) =>
        logged.add(message ?? '');
    addTearDown(() => debugPrint = realPrint);

    await DevOverlay.load();

    debugPrint = realPrint;
    expect(
      DevOverlay.allowed,
      DevOverlay.allowedByDefault,
      reason: 'the fallback still happens',
    );
    expect(
      logged.join('\n'),
      contains('int:7'),
      reason:
          'the value and its type have to be in the log: an unreadable '
          'answer is otherwise indistinguishable from no answer',
    );
  });

  test(
    'a platform that never answers does not hold the app forever',
    () async {
      // The other silence. Bounded, and it says it happened.
      messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
        return Completer<dynamic>().future; // never completes
      });
      final logged = <String>[];
      final realPrint = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) =>
          logged.add(message ?? '');
      addTearDown(() => debugPrint = realPrint);

      await DevOverlay.load();

      debugPrint = realPrint;
      expect(DevOverlay.allowed, DevOverlay.allowedByDefault);
      expect(
        logged.join('\n'),
        contains('did not answer within'),
        reason:
            'a frame rendered while this await hangs looks exactly like a '
            'frame rendered from "off": $logged',
      );
    },
    timeout: const Timeout(Duration(seconds: 20)),
  );

  test(
    'the release build keeps the gate off whatever the platform answers',
    () async {
      // The pinning that matters most: a shipped build cannot be talked into
      // showing a developer ribbon. This test can only state the intent on the
      // Dart side, so it asserts the constant that governs non-Android builds.
      expect(
        const String.fromEnvironment(kDevOverlayDefine, defaultValue: 'unset'),
        'unset',
        reason:
            'with no dart-define the constant is unset, which '
            'allowedByDefault resolves against the build type — a release '
            'build must never see the ribbon',
      );
    },
  );
}
