// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// What has just arrived is announced room by room; what piled up long ago is
// told in one notification with the number of chats, for any account.

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/notification_decision.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'notification_l10n_en.dart';

class _Poll implements MatrixBackend, EventNotifyActionsSource {
  _Poll(this.results);
  final List<BCSyncResult> results;
  final asked = <String>[];
  var _i = 0;

  @override
  Future<EventNotifyActions> eventNotifyActions(
    String roomId,
    String eventId,
  ) async {
    asked.add(roomId);
    return const EventNotifyActions(notify: true, highlight: false);
  }

  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async =>
      _i < results.length ? results[_i++] : null;
  @override
  String? get userId => '@me:localhost';
  @override
  Future<List<BCRoom>> getRooms() async => const [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(loadEnL10n);
  TestWidgetsFlutterBinding.ensureInitialized();

  test('old messages come as one notification with the chats', () async {
    final shown = <Map<Object?, Object?>>[];
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          (call) async {
            if (call.method == 'show') shown.add(call.arguments as Map);
            return call.method == 'initialize' ? true : null;
          },
        );
    SharedPreferences.setMockInitialValues({});
    await AppState().setBool(SettingKeys.notifyGroupRooms, true);
    BCRoom room(String id, Duration age) => BCRoom(
      id,
      name: id,
      latestEvent: BCEvent(
        'e$id',
        senderId: '@other:localhost',
        body: 'hi',
        eventType: 'm.room.message',
        originServerTs: DateTime.now().subtract(age).millisecondsSinceEpoch,
      ),
    );
    final backend = _Poll([
      BCSyncResult(
        'b1',
        rooms: [
          room('!weeks:l', const Duration(days: 40)),
          room('!days:l', const Duration(days: 2)),
          room('!now:l', const Duration(minutes: 1)),
        ],
      ),
    ]);
    final sync = SyncUseCase(backend);
    await sync.initNotifications();
    addTearDown(sync.dispose);
    sync.start();
    for (var i = 0; i < 100 && backend.asked.length < 3; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await sync.notificationsIdleForTest;
    final titles = [for (final n in shown) n['title']];
    expect(titles.where((t) => t == '!weeks:l' || t == '!days:l'), isEmpty);
    expect(titles, contains('!now:l'));
    final missed = shown.where((n) => n['title'] == 'Missed messages');
    expect([for (final n in missed) n['body']], ['New messages in 2 chats']);
  });
}
