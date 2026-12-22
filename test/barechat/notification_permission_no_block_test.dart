// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Start-up must not wait for a person: on macOS/iOS the OS notification prompt
// completes only when somebody answers it. The fake platform channel below
// behaves like that prompt nobody answers.
import 'dart:async';

import 'package:barechat/barechat/app/push_usecase.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _channel = MethodChannel('dexterous.com/flutter/local_notifications');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final platform in [TargetPlatform.macOS, TargetPlatform.iOS]) {
    group('notification permission never answered (${platform.name})', () {
      final asked = <Map<Object?, Object?>>[];

      setUp(() {
        SharedPreferences.setMockInitialValues({});
        asked.clear();
        debugDefaultTargetPlatformOverride = platform;
        if (platform == TargetPlatform.macOS) {
          MacOSFlutterLocalNotificationsPlugin.registerWith();
        } else {
          IOSFlutterLocalNotificationsPlugin.registerWith();
        }
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_channel, (call) {
              final args = call.arguments is Map
                  ? call.arguments as Map<Object?, Object?>
                  : const <Object?, Object?>{};
              final asks =
                  call.method == 'requestPermissions' ||
                  (call.method == 'initialize' &&
                      (args['requestAlertPermission'] == true ||
                          args['requestSoundPermission'] == true ||
                          args['requestBadgePermission'] == true));
              if (!asks) return Future<Object?>.value();
              asked.add({'method': call.method, ...args});
              return Completer<Object?>().future;
            });
      });

      tearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_channel, null);
        debugDefaultTargetPlatformOverride = null;
      });

      test('backend init completes and asks for nothing', () async {
        await BareChatBackend().init().timeout(const Duration(seconds: 10));
        expect(asked, isEmpty);
      });

      test(
        'push init after login asks, without waiting for the answer',
        () async {
          await PushUseCase(
            BareChatBackend(),
          ).init().timeout(const Duration(seconds: 10));
          await pumpEventQueue();
          expect(asked, [
            {
              'method': 'requestPermissions',
              'alert': true,
              'badge': true,
              'sound': true,
              if (platform == TargetPlatform.macOS) ...{
                'provisional': false,
                'critical': false,
                'providesAppNotificationSettings': false,
              } else ...{
                'provisional': false,
                'critical': false,
                'carPlay': false,
                'providesAppNotificationSettings': false,
              },
            },
          ]);
        },
      );
    });
  }
}
