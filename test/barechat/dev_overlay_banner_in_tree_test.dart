// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The DEBUG ribbon must not be in the widget tree of a build that was told to
// keep the developer overlay off.
//
// The gate that measures the audit captures counts "1115 ribbon pixels" in the
// top-right corner of the frame. Everything else in this suite pins the switch
// or the source text; nothing so far pinned the TREE, which is the only thing
// the capture actually sees. So this mounts the real `App` widget with the
// platform answering `devOverlayAllowed: false` and asserts the framework's own
// `CheckedModeBanner` is absent -- the widget the framework inserts at
// `widgets/app.dart:1772` precisely when `debugShowCheckedModeBanner` is true.
//
// A build told to keep the overlay off but still carrying the banner renders
// 1115 pixels of dark red in every frame the audit photographs, which is the
// measurement this task was opened on. Whether the switch arrived is a
// different question and is pinned elsewhere; this one is only: given the
// switch said no, is the ribbon in the tree?
import 'dart:async';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/features/dev_overlay.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/widgets/fluffy_chat_app.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('im.barechat/security');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  void answerPlatform({required bool devOverlayAllowed}) {
    messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
      if (call.method == 'getBuildFlags') {
        return <String, Object?>{'devOverlayAllowed': devOverlayAllowed};
      }
      return null;
    });
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettings.init(loadWebConfigFile: false);
    await AppState().init();
    DevOverlay.resetForTest();
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    DevOverlay.resetForTest();
  });

  testWidgets(
    'the framework ribbon is absent from the tree when the overlay switch '
    'says off',
    (tester) async {
      answerPlatform(devOverlayAllowed: false);
      await DevOverlay.load();
      expect(
        DevOverlay.allowed,
        isFalse,
        reason: 'the platform said so; the gate must have taken the answer',
      );

      await tester.pumpWidget(const App());
      // pumpAndSettle, not pump: the app's localisations delegate loads its
      // message library asynchronously, and a bare pump leaves that zero-length
      // timer pending at teardown -- which the test binding reports as a failure
      // of THIS test rather than of the thing it is measuring.
      await tester.pumpAndSettle();

      expect(
        find.byType(CheckedModeBanner),
        findsNothing,
        reason:
            'a build told to keep the developer overlay off must not put '
            'Flutter\'s DEBUG ribbon in the tree -- that ribbon is the '
            '"1115 ribbon pixels" the audit frame gate measures in the '
            'top-right corner, in every frame, whatever the switch said',
      );
    },
  );

  testWidgets(
    'the ribbon IS in the tree when the overlay switch says on, so the test '
    'above is not passing by accident',
    (tester) async {
      answerPlatform(devOverlayAllowed: true);
      await DevOverlay.load();
      expect(DevOverlay.allowed, isTrue);

      await tester.pumpWidget(const App());
      // pumpAndSettle, not pump: the app's localisations delegate loads its
      // message library asynchronously, and a bare pump leaves that zero-length
      // timer pending at teardown -- which the test binding reports as a failure
      // of THIS test rather than of the thing it is measuring.
      await tester.pumpAndSettle();

      expect(
        find.byType(CheckedModeBanner),
        findsOneWidget,
        reason:
            'a developer build that asks for the overlay must still get it: '
            'a gate that is stuck off is the same defect wearing the other hat, '
            'and this is what keeps the test above honest',
      );
    },
  );

  testWidgets(
    'a late answer of off still takes the ribbon back out of the tree',
    (tester) async {
      // The shape the device measured: the switch is READ while the app widget
      // is built, and the platform's answer arrives after. If the tree is built
      // once from the compile-time default and never revisited, a build told to
      // keep the overlay off carries the ribbon for the whole session -- and no
      // amount of correct flag plumbing is visible in a capture.
      answerPlatform(devOverlayAllowed: false);
      DevOverlay.resetForTest();
      // Nothing has answered yet: the platform call has not gone out.
      expect(DevOverlay.allowed, DevOverlay.allowedByDefault);

      await tester.pumpWidget(const App());
      // pumpAndSettle, not pump: the app's localisations delegate loads its
      // message library asynchronously, and a bare pump leaves that zero-length
      // timer pending at teardown -- which the test binding reports as a failure
      // of THIS test rather than of the thing it is measuring.
      await tester.pumpAndSettle();

      final before = find.byType(CheckedModeBanner).evaluate().length;

      await DevOverlay.load();
      await tester.pump();
      await tester.pump();

      expect(
        DevOverlay.listenable.value,
        isFalse,
        reason: 'the late answer must reach the listenable the tree listens to',
      );
      expect(
        find.byType(CheckedModeBanner),
        findsNothing,
        reason:
            'the ribbon has to LEAVE the tree once the switch says off; it '
            'was in it $before time(s) before the answer arrived, which is '
            'exactly the frame the audit photographed',
      );
    },
  );
}
