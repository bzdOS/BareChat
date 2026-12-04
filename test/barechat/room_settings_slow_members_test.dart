// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Room settings must not wait on the network member list: the page renders
// as soon as the local room is read, and only the members section waits.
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
  _FakeBackend({this.members, this.roomError = false});
  final Future<List<BCUser>> Function()? members;
  final bool roomError;
  @override
  String? get userId => '@a:example.org';
  @override
  Future<BCRoom?> getRoom(String roomId) async {
    if (roomError) throw Exception('room boom');
    return BCRoom(roomId, name: 'Room', membership: BCMembership.join);
  }

  @override
  Future<List<BCUser>> getMembers(String roomId) => members!();
  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.isGetter) return null;
    return Future<dynamic>.value(null);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  // Bounded pumps: pumpAndSettle would hang on the inline spinner, and the
  // deferred l10n load needs a few frames.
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

  const loading = ValueKey('members-loading');

  testWidgets('a: members never arrive, page is still usable', (tester) async {
    final never = Completer<List<BCUser>>();
    await pumpPage(tester, _FakeBackend(members: () => never.future));
    expect(find.text('Включить шифрование'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Room'), findsOneWidget);
    expect(find.byKey(loading), findsOneWidget);
    // The only indicator is the small inline one, not a full-page spinner.
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  testWidgets('b: members arrive later and fill the section', (tester) async {
    final c = Completer<List<BCUser>>();
    await pumpPage(tester, _FakeBackend(members: () => c.future));
    expect(find.byKey(loading), findsOneWidget);
    expect(find.text('Участники (3)'), findsNothing);
    c.complete([
      BCUser('@a:example.org', powerLevel: 100),
      BCUser('@b:example.org', powerLevel: 0),
      BCUser('@c:example.org', powerLevel: 0),
    ]);
    await settle(tester);
    expect(find.byKey(loading), findsNothing);
    expect(find.text('Участники (3)'), findsWidgets);
    expect(find.text('Включить шифрование'), findsOneWidget);
  });

  testWidgets('c: members fail, page usable with failed notice', (
    tester,
  ) async {
    await pumpPage(
      tester,
      _FakeBackend(members: () async => throw Exception('net down')),
    );
    expect(find.byKey(loading), findsNothing);
    expect(
      find.textContaining('Не удалось загрузить список участников'),
      findsOneWidget,
    );
    expect(find.text('Включить шифрование'), findsOneWidget);
  });

  testWidgets('d: getRoom failure still shows the error', (tester) async {
    await pumpPage(
      tester,
      _FakeBackend(members: () async => [], roomError: true),
    );
    expect(find.textContaining('room boom'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}
