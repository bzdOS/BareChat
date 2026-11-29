// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Room settings: after a confirmed "enable encryption" the page must show the
// encrypted state at once (no "not encrypted" line, no enable button, one
// consistent status), and Back must still leave the page.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/room_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!room:example.org';

class _FakeBackend implements MatrixBackend {
  int enableCalls = 0;
  @override
  String? get userId => '@a:example.org';
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Room', membership: BCMembership.join);
  @override
  Future<List<BCUser>> getMembers(String roomId) async => [];
  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;
  @override
  Future<void> enableEncryption(String roomId) async => enableCalls++;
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

  Future<_FakeBackend> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fake = _FakeBackend();
    BareChatBackend.injectTestBackend(fake);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (c, s) => Scaffold(
            body: TextButton(
              onPressed: () => c.push('/s'),
              child: const Text('open'),
            ),
          ),
        ),
        GoRoute(
          path: '/s',
          builder: (c, s) => const BCRoomSettings(roomId: _roomId),
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(
        routerConfig: router,
        locale: const Locale('ru'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return fake;
  }

  testWidgets('A: page reflects encryption after a confirmed enable', (
    tester,
  ) async {
    final fake = await pumpPage(tester);
    expect(find.textContaining('не зашифрована'), findsOneWidget);
    expect(find.text('Включить шифрование'), findsOneWidget);
    await tester.tap(find.text('Включить шифрование'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Включить').last);
    await tester.pumpAndSettle();
    expect(fake.enableCalls, 1);
    expect(find.text('Шифрование включено'), findsOneWidget); // snackbar
    expect(find.textContaining('не зашифрована'), findsNothing);
    expect(find.text('Включить шифрование'), findsNothing);
    expect(find.text('Сквозное шифрование'), findsWidgets);
    // Back leaves the page (no dialog/route left open).
    await tester.tap(find.byTooltip('Назад'));
    await tester.pumpAndSettle();
    expect(find.byType(BCRoomSettings), findsNothing);
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('B: unencrypted page shows one consistent status line', (
    tester,
  ) async {
    await pumpPage(tester);
    expect(find.textContaining('не зашифрована'), findsOneWidget);
    expect(find.text('Шифрование защищает содержимое сообщений.'), findsNothing);
    expect(find.text('Шифрование защищает все сообщения.'), findsNothing);
  });

  test('C: confirmed enableEncryption marks the RoomStore room encrypted', () async {
    BareChatBackend.injectTestBackend(_FakeBackend());
    final b = BareChatBackend();
    final store = b.syncStoreForTest;
    store.merge([BCRoom(_roomId, name: 'Room', membership: BCMembership.join)]);
    expect(store.rooms.single.isEncrypted, isFalse);
    await b.enableEncryption(_roomId);
    expect(store.rooms.single.isEncrypted, isTrue);
    expect(b.rooms.single.isEncrypted, isTrue);
  });
}
