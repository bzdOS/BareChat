// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The room's "Sending disabled · offline" banner must not appear during the
// initial sync window.
//
// Found on a live capture: opening a media room with the network up printed the
// banner at ~+2s and hid it again at ~+27s, when the first sync landed — the
// network was never down (a curl to the same address answered 200 throughout).
// The banner is gated on `_syncOnline`, which starts false, so an ungated check
// printed "offline" for a room that had simply not synced yet.
//
// This mounts the real BCChatView on a backend whose poll never produces a sync
// result, which holds the initial sync window open: nothing has synced, so the
// banner must stay away. The assertion is on the banner's own string — a
// screen-height or colour check would be satisfied by any layout change and
// would stay green if the banner came back.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!offline-banner:localhost';

/// A backend whose poll never yields a sync result, so the room stays in its
/// initial sync window for as long as the test runs.
class _NeverSyncingBackend implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<BCSyncResult?> syncPoll() async => null;

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult([
    BCEvent(
      r'$t1',
      senderId: '@bob:localhost',
      body: 'a probe message',
      messageType: 'm.text',
      eventType: 'm.room.message',
      originServerTs: 1700000000000,
    ),
  ], end: '');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });

  setUp(() {
    BareChatBackend.injectTestBackend(_NeverSyncingBackend());
  });

  tearDown(BareChatBackend.resetBackend);

  Future<void> openRoom(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCChatView(roomId: _roomId),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  testWidgets(
    'no offline banner in the initial sync window, with the network up',
    (tester) async {
      await openRoom(tester);
      // The room rendered (its message is there), so the absence below cannot
      // pass on an empty tree.
      expect(find.textContaining('a probe message'), findsWidgets);

      // Hold the initial sync window open for the 30s the live probe watched.
      await tester.pump(const Duration(seconds: 30));

      expect(
        find.text('Sending disabled · offline'),
        findsNothing,
        reason:
            'the room has not synced yet, which is not the same as the '
            'connection being down; the banner used to show at ~+2s and clear '
            'at ~+27s on the first sync, with the network never down',
      );
    },
  );
}
