// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Opening a room cancels its notification. On Linux the plugin rewrites a file
// on the UI thread for every cancel, so one is made only for what was shown.
import 'package:barechat/barechat/app/push_usecase.dart';
import 'package:barechat/barechat/app/shown_notifications.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications_platform_interface/flutter_local_notifications_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Plugin extends FlutterLocalNotificationsPlatform
    with MockPlatformInterfaceMixin {
  final List<int> cancelled = [];

  @override
  Future<void> cancel({required int id}) async => cancelled.add(id);
}

class _Backend implements BareChatBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test(
    'Linux: a cancel reaches the plugin once, and only after a show',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      var cancels = 0;
      Future<void> cancel() async => cancels++;

      await cancelShownNotification(7, cancel);
      expect(cancels, 0);

      await noteNotificationShown(7);
      await cancelShownNotification(8, cancel);
      expect(cancels, 0);
      await cancelShownNotification(7, cancel);
      await cancelShownNotification(7, cancel);
      expect(cancels, 1);
    },
  );

  test('other platforms: every cancel reaches the plugin at once', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    var cancels = 0;
    cancelShownNotification(7, () async => cancels++);
    expect(cancels, 1);
  });

  test(
    'Linux: opening a room with nothing shown leaves the plugin alone',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final plugin = _Plugin();
      FlutterLocalNotificationsPlatform.instance = plugin;

      PushUseCase(_Backend()).cancelRoomNotification('!room:example.org');
      await pumpEventQueue();

      expect(plugin.cancelled, isEmpty);
    },
  );
}
