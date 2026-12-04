// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Room settings must render from the locally synced room list and not wait
// on getRoom (which can reach the network on a hung homeserver).
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/room_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!room:example.org';

class _FakeBackend implements MatrixBackend {
  _FakeBackend({required this.local, required this.getRoomFn});
  final List<BCRoom> local;
  final Future<BCRoom?> Function() getRoomFn;
  @override
  String? get userId => '@a:example.org';
  @override
  Future<BCRoom?> getRoom(String roomId) => getRoomFn();
  @override
  Future<List<BCUser>> getMembers(String roomId) async => [];
  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.isGetter) return null;
    return Future<dynamic>.value(null);
  }
}

BCRoom _room({String? topic, bool enc = false}) => BCRoom(
  _roomId,
  name: 'Seed',
  topic: topic,
  isEncrypted: enc,
  membership: BCMembership.join,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pumpPage(WidgetTester tester, _FakeBackend fake) async {
    tester.view.physicalSize = const Size(900, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    BareChatBackend.injectTestBackend(fake);
    // The locally synced room list: the app's RoomStore.
    BareChatBackend().syncStoreForTest.merge(fake.local);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCRoomSettings(roomId: _roomId),
      ),
    );
    await settle(tester);
  }

  testWidgets('a: local record, getRoom hangs: page usable', (tester) async {
    final never = Completer<BCRoom?>();
    await pumpPage(
      tester,
      _FakeBackend(local: [_room()], getRoomFn: () => never.future),
    );
    expect(find.widgetWithText(TextField, 'Seed'), findsOneWidget);
    expect(find.text('Включить шифрование'), findsOneWidget);
    // Only the inline members spinner may exist; the page body is there.
    expect(find.byType(Scaffold), findsOneWidget);
  });

  testWidgets('b: getRoom later brings a new topic', (tester) async {
    final c = Completer<BCRoom?>();
    await pumpPage(
      tester,
      _FakeBackend(local: [_room()], getRoomFn: () => c.future),
    );
    expect(find.widgetWithText(TextField, 'New topic'), findsNothing);
    c.complete(_room(topic: 'New topic'));
    await settle(tester);
    expect(find.widgetWithText(TextField, 'New topic'), findsOneWidget);
  });

  testWidgets('c: no local record, getRoom hangs: full-page spinner', (
    tester,
  ) async {
    final never = Completer<BCRoom?>();
    await pumpPage(
      tester,
      _FakeBackend(local: [], getRoomFn: () => never.future),
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Включить шифрование'), findsNothing);
  });

  testWidgets('d: local record, getRoom throws: page stays usable', (
    tester,
  ) async {
    await pumpPage(
      tester,
      _FakeBackend(
        local: [_room()],
        getRoomFn: () async => throw Exception('room boom'),
      ),
    );
    expect(find.textContaining('room boom'), findsNothing);
    expect(find.text('Включить шифрование'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Seed'), findsOneWidget);
  });

  testWidgets('e: encrypted locally, getRoom says unencrypted: stays', (
    tester,
  ) async {
    final c = Completer<BCRoom?>();
    await pumpPage(
      tester,
      _FakeBackend(local: [_room(enc: true)], getRoomFn: () => c.future),
    );
    expect(find.widgetWithText(TextField, 'Seed'), findsOneWidget);
    expect(find.text('Включить шифрование'), findsNothing);
    c.complete(_room());
    await settle(tester);
    expect(find.widgetWithText(TextField, 'Seed'), findsOneWidget);
    expect(find.text('Включить шифрование'), findsNothing);
  });
}
