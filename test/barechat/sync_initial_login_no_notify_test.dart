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

Future<SyncUseCase> _run(bool fromLogin) async {
  SharedPreferences.setMockInitialValues({});
  await AppState().setBool(SettingKeys.notifyGroupRooms, true);
  await AppState().setBool(SettingKeys.notifyFirstUnreadOnly, false);
  final uc = SyncUseCase(
    _Backend([
      BCSyncResult('b1', rooms: [_room('!a:l', 'old1'), _room('!b:l', 'old2')]),
      BCSyncResult('b2', rooms: [_room('!a:l', 'new1')]),
    ]),
  );
  await uc.initNotifications();
  final two = uc.onSync.take(2).toList();
  uc.start(fromLogin: fromLogin);
  await two.timeout(const Duration(seconds: 8));
  // REQ-PUSH-031: notifications run after the emit; let them finish.
  await uc.notificationsIdleForTest;
  uc.stop();
  return uc;
}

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
    'login start: initial batch of old events raises nothing, the next batch notifies',
    () async {
      final uc = await _run(true);
      expect(_style(uc, '!b:l'), 'none', reason: 'old history must not notify');
      expect(
        _style(uc, '!a:l'),
        'hello new1',
        reason: 'only the post-initial event notifies, old1 stays silent',
      );
      expect(
        uc.shouldShowGroupSummary,
        isFalse,
        reason: 'one room only -> no summary; history alone never builds one',
      );
      expect(
        uc.knownLatestEventsForTest['!b:l'],
        'old2',
        reason: 'initial events are recorded as seen',
      );
    },
  );

  test(
    'no login flag: the first batch notifies as before (REQ-PUSH-016 cold start)',
    () async {
      final uc = await _run(false);
      expect(_style(uc, '!b:l'), 'hello old2');
      expect(
        _style(uc, '!a:l'),
        'old1|new1'
            .replaceAll('old1', 'hello old1')
            .replaceAll('new1', 'hello new1'),
      );
      expect(uc.shouldShowGroupSummary, isTrue);
    },
  );
}
