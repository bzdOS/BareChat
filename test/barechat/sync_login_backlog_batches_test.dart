// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/notification_decision.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'notification_l10n_en.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Backend implements MatrixBackend, EventNotifyActionsSource {
  /// The account's default push rules: every event notifies.
  @override
  Future<EventNotifyActions> eventNotifyActions(String roomId, String eventId) async =>
      const EventNotifyActions(notify: true, highlight: false);

  final List<BCSyncResult?> results;
  int i = 0;
  _Backend(this.results);
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async =>
      i >= results.length ? null : results[i++];
  @override
  String? get userId => '@me:localhost';
  @override
  Future<List<BCRoom>> getRooms() async => const [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCRoom _room(String id, String ev) => BCRoom(
  id,
  name: id,
  hasNewMessages: true,
  latestEvent: BCEvent(
    ev,
    senderId: '@other:example.org',
    body: 'hello $ev',
    eventType: 'm.room.message',
  ),
);

String _style(SyncUseCase uc, String id) =>
    (uc
        .messagingStyleFor(
          id,
          conversationTitle: id,
          isGroup: false,
          l10n: enL10n,
        )
        ?.messages
        ?.map((m) => m.text)
        .join('|')) ??
    'none';

void main() {
  setUpAll(loadEnL10n);
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'login backlog in several batches posts nothing; a later message posts once',
    () async {
      SharedPreferences.setMockInitialValues({});
      await AppState().setBool(SettingKeys.notifyGroupRooms, true);
      await AppState().setBool(SettingKeys.notifyFirstUnreadOnly, false);
      final uc = SyncUseCase(
        _Backend([
          BCSyncResult('b1', rooms: [_room('!a:l', 'a1'), _room('!b:l', 'b1')]),
          BCSyncResult('b2', rooms: [_room('!c:l', 'c1'), _room('!d:l', 'd1')]),
          BCSyncResult('b3', rooms: [_room('!e:l', 'e1'), _room('!f:l', 'f1')]),
          BCSyncResult('b4', rooms: const []),
          BCSyncResult('b5', rooms: [_room('!a:l', 'new1')]),
        ]),
      );
      await uc.initNotifications();
      final all = uc.onSync.take(5).toList();
      uc.start(fromLogin: true);
      await all.timeout(const Duration(seconds: 15));
      // REQ-PUSH-031: notifications run after the emit, on a chain that
      // drops its work once the loop is stopped: wait before stopping.
      await uc.notificationsIdleForTest;
      uc.stop();
      for (final r in ['!b:l', '!c:l', '!d:l', '!e:l', '!f:l']) {
        expect(
          _style(uc, r),
          'none',
          reason: 'backlog room $r must stay silent',
        );
      }
      expect(_style(uc, '!a:l'), 'hello new1', reason: 'only the new message');
      expect(uc.shouldShowGroupSummary, isFalse);
    },
  );
}
