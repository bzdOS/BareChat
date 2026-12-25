// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// What the app lock covers: a hidden desktop window, a session without an
// account, the pause after wrong entries, and what a notification says and does.
import 'package:barechat/barechat/app/app_lock_usecase.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/app/push_usecase.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:barechat/barechat/ui/app_lock_screen.dart';
import 'package:barechat/barechat/ui/widgets/app_lock_gate.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/utils/platform_infos.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'notification_l10n_en.dart';

class _Backend implements MatrixBackend {
  final List<String> calls = [];

  @override
  bool get isLoggedIn => false;

  @override
  String? get userId => null;

  @override
  Future<String?> sendMessage(
    String roomId,
    String body, {
    String? sendToken,
  }) async {
    calls.add('send');
    return r'$e';
  }

  @override
  Future<void> markRead(String roomId, String eventId) async =>
      calls.add('read');

  @override
  void dispose() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadEnL10n);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStoragePlatform.instance = TestFlutterSecureStoragePlatform(
      {'barechat_app_lock_pin': '1234'},
    );
  });
  tearDown(() async {
    PlatformInfos.supportsAppLockOverride = null;
    await AppState().setAppLockEnabled(false);
    BareChatBackend.resetBackend();
  });

  group('the pause after wrong entries', () {
    test('it starts at the fifth, grows, and no PIN is checked in it', () async {
      var now = DateTime(2026);
      final lock = AppLockUseCase(now: () => now);
      for (var i = 0; i < AppLockUseCase.freeAttempts; i++) {
        expect(await lock.verifyPin('0000'), isFalse);
        expect(await lock.retryAfter(), Duration.zero);
      }
      expect(await lock.verifyPin('0000'), isFalse);
      expect(await lock.retryAfter(), AppLockUseCase.firstPause);
      expect(await lock.verifyPin('1234'), isFalse, reason: 'not looked at');
      // Another instance, as after a restart, sees the same pause.
      expect(
        await AppLockUseCase(now: () => now).retryAfter(),
        AppLockUseCase.firstPause,
      );
      now = now.add(AppLockUseCase.firstPause);
      expect(await lock.verifyPin('0000'), isFalse);
      expect(await lock.retryAfter(), AppLockUseCase.firstPause * 2);
      now = now.subtract(const Duration(days: 3));
      expect(await lock.retryAfter(), AppLockUseCase.firstPause * 2);
      now = now.add(const Duration(days: 4));
      expect(await lock.verifyPin('1234'), isTrue);
      expect(await lock.verifyPin('0000'), isFalse);
      expect(await lock.retryAfter(), Duration.zero, reason: 'counted anew');
    });

    test('it is never longer than the longest one', () {
      expect(AppLockUseCase.pauseAfter(500), AppLockUseCase.longestPause);
    });
  });

  group('the gate', () {
    Future<void> pumpGate(WidgetTester t) async {
      BareChatBackend.injectTestBackend(_Backend());
      PlatformInfos.supportsAppLockOverride = true;
      await AppState().setAppLockEnabled(true);
      await t.pumpWidget(
        const MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: AppLockGate(child: Placeholder()),
        ),
      );
      await t.pumpAndSettle();
    }

    testWidgets('it locks without an account, and again when a desktop window '
        'is hidden', (t) async {
      await pumpGate(t);
      expect(find.byType(AppLockScreen), findsOneWidget);
      expect(find.byType(Placeholder), findsNothing);
      t.widget<AppLockScreen>(find.byType(AppLockScreen)).onUnlocked();
      await t.pumpAndSettle();
      expect(find.byType(Placeholder), findsOneWidget);
      for (final s in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
      ]) {
        t.binding.handleAppLifecycleStateChanged(s);
      }
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(find.byType(Placeholder), findsNothing);
    }, skip: !PlatformInfos.isDesktop);
  });

  group('notifications with the lock on', () {
    const reply = NotificationResponse(
      notificationResponseType:
          NotificationResponseType.selectedNotificationAction,
      actionId: 'reply',
      input: 'on my way',
      payload: r'!r:x|$e1',
    );

    test('say nothing of what was written', () async {
      await AppState().setAppLockEnabled(true);
      final useCase = SyncUseCase(_Backend());
      final room = BCRoom('!r:x', name: 'Room');
      await useCase.debugShowRoomNotification(
        room,
        BCEvent(
          'e1',
          senderId: '@a:x',
          body: 'the code is 7',
          eventType: 'm.room.message',
        ),
      );
      expect(useCase.lastPostedBodyForTest, enL10n.chatViewNewMessageTooltip);
      final style = useCase.messagingStyleFor(
        '!r:x',
        conversationTitle: 'Room',
        isGroup: false,
        l10n: enL10n,
        locked: true,
      );
      expect(style!.messages!.map((m) => m.text), [
        enL10n.chatViewNewMessageTooltip,
      ]);
    });

    test('turning the lock on takes down those already shown', () async {
      final dismissed = <String>[];
      expect(await turnAppLockOn(['!a:x', '!b:x'], dismissed.add), isTrue);
      expect(AppState().appLockEnabled, isTrue);
      expect(dismissed, ['!a:x', '!b:x']);
    });

    test('a quick reply of an earlier one is not sent', () async {
      // The switch as a background isolate reads it: from the stored setting.
      SharedPreferences.setMockInitialValues({'app_lock_enabled': true});
      final backend = _Backend();
      await handleBackgroundNotificationResponse(
        reply,
        backendFactory: () async => backend,
        cancelNotification: (_) {},
      );
      expect(backend.calls, isEmpty);

      BareChatBackend.injectTestBackend(backend);
      final push = PushUseCase(BareChatBackend());
      String? opened;
      push.onNotificationTap = (room, _) => opened = room;
      push.handleNotificationResponse(reply);
      await pumpEventQueue();
      expect(backend.calls, isEmpty);
      expect(opened, '!r:x');
    });
  });
}
