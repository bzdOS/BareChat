// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// Addresses of chats and users: what each names, what the app shows for it,
// and that following one joins nothing and sends nothing.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/deep_links.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/open_link.dart';
import 'package:barechat/barechat/ui/widgets/chat_load_error.dart';
import 'package:barechat/barechat/ui/widgets/bubble/permalink.dart';
import 'package:barechat/barechat/ui/widgets/bubble/text_spans.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/finders.g.dart';

class _Backend implements MatrixBackend {
  final List<List<String>?> made = [];

  /// Whether the server answers a sync, and the rooms of its answer.
  bool answers = false;
  List<BCRoom> synced = [];

  @override
  String? get userId => '@me:s';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async =>
      answers ? BCSyncResult('t', rooms: synced) : null;
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => synced.any((r) => r.id == roomId)
      ? BCMessagesResult(<BCEvent>[], end: '')
      : throw Exception('404 M_NOT_FOUND');
  @override
  Future<BCRoom?> getRoom(String roomId) async => null;
  @override
  Future<List<BCRoom>> getRooms() async => [];
  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;
  @override
  Future<List<String>> getIgnoredUsers() async => const [];
  @override
  Future<String?> getRoomImagePack(String roomId) async => null;
  @override
  Future<String?> getUserImagePack() async => null;
  @override
  Future<List<BCUser>> getMembers(String roomId) async => const [];
  @override
  String? getAccessTokenSync() => null;
  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async =>
      const [];
  @override
  Future<String?> createRoom({
    String? name,
    String? topic,
    bool isDm = false,
    List<String>? inviteUserIds,
    bool? encrypt,
  }) async {
    made.add(inviteUserIds);
    return '!dm:s';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<GoRouter> _pump(WidgetTester tester) async {
  final router = GoRouter(
    routes: [
      GoRoute(path: '/', builder: (_, _) => const Scaffold()),
      GoRoute(path: '/bc/rooms/:roomid', builder: (_, _) => const Scaffold()),
    ],
  );
  await tester.pumpWidget(
    MaterialApp.router(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    ),
  );
  await tester.pumpAndSettle();
  return router;
}

String _at(GoRouter router) =>
    router.routerDelegate.currentConfiguration.uri.toString();

void main() {
  late _Backend backend;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });
  setUp(() {
    backend = _Backend();
    BareChatBackend.injectTestBackend(backend);
    BareChatBackend().syncStoreForTest.merge([
      BCRoom('!a:s', name: 'a', canonicalAlias: '#a:s'),
    ]);
    addTearDown(BareChatBackend.resetBackend);
  });

  test('what an address names', () {
    const table = <String, (String, String?)?>{
      'im.barechat://chat/!r:s': ('!r:s', null),
      'im.barechat://chat/%21r%3As': ('!r:s', null),
      'im.barechat://chat/!r:s/call': ('!r:s', null),
      'im.barechat://chat/!r:s/call?video=true': ('!r:s', null),
      'https://matrix.to/#/!r:s': ('!r:s', null),
      'https://matrix.to/#/!r:s?via=s': ('!r:s', null),
      'https://matrix.to/#/!r:s/\$e?via=s': ('!r:s', r'$e'),
      'https://matrix.to/#/%23a%3As': ('#a:s', null),
      'https://matrix.to/#/@u:s': ('@u:s', null),
      'matrix:#/!r:s/\$e': ('!r:s', r'$e'),
      'matrix:roomid/r:s': ('!r:s', null),
      'matrix:roomid/r:s?via=s&action=join': ('!r:s', null),
      'matrix:roomid/r:s/e/abc?via=s': ('!r:s', r'$abc'),
      'matrix:r/a:s': ('#a:s', null),
      'matrix:r/a:s/e/abc': ('#a:s', r'$abc'),
      'matrix:u/u:s?action=chat': ('@u:s', null),
      'matrix://s/r/a:s': ('#a:s', null),
      'matrix:': null,
      'matrix:r': null,
      'matrix:r/': null,
      'matrix:x/a:s': null,
      'matrix:!r:s': null,
      'im.barechat://chat': null,
      'im.barechat://chat/': null,
      'im.barechat://chat/x': null,
      'im.barechat://call/!r:s': null,
      'https://matrix.to/': null,
      'https://matrix.to/#/x': null,
      'https://example.org/#/!r:s': null,
    };
    for (final MapEntry(:key, :value) in table.entries) {
      final target = targetFromUri(Uri.parse(key));
      expect(
        target == null ? null : (target.roomId, target.eventId),
        value,
        reason: key,
      );
    }
    expect(matrixToTarget('https://matrix.to/#/!r:s')?.roomId, '!r:s');
    expect(matrixToTarget('matrix:r/a:s'), isNull);
  });

  test('a message offers a matrix: address as a link', () {
    const text = 'see matrix:r/a:s and matrix:u/u:s now, not matrix: itself';
    expect(
      [for (final m in linkRegExp.allMatches(text)) m.group(0)],
      ['matrix:r/a:s', 'matrix:u/u:s'],
    );
  });

  testWidgets('a room opens at the event, an alias at its room', (
    tester,
  ) async {
    final router = await _pump(tester);
    await openLinkTarget(router, '!r:s', r'$e');
    await tester.pumpAndSettle();
    expect(_at(router), '/bc/rooms/!r%3As?event=%24e');
    await openLinkTarget(router, '#a:s', null);
    await tester.pumpAndSettle();
    expect(_at(router), '/bc/rooms/!a%3As');
    expect(backend.made, isEmpty);
  });

  testWidgets('an unknown alias and an unknown address are answered', (
    tester,
  ) async {
    final router = await _pump(tester);
    for (final say in [
      () => openLinkTarget(router, '#no:s', null),
      () async => sayLinkUnknown(router),
    ]) {
      await say();
      await tester.pumpAndSettle();
      expect(DialogFinders.linkAnswer, findsOneWidget);
      expect(_at(router), '/');
      ScaffoldMessenger.of(
        tester.element(find.byType(Scaffold)),
      ).removeCurrentSnackBar();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('a user address shows a profile; only its button makes a chat', (
    tester,
  ) async {
    final router = await _pump(tester);
    for (final press in [false, true]) {
      final open = openLinkTarget(router, '@u:s', null);
      await tester.pumpAndSettle();
      expect(backend.made, isEmpty);
      await tester.tap(
        press
            ? DialogFinders.linkUserMessage
            : find.descendant(
                of: find.byType(AlertDialog),
                matching: find.byType(TextButton),
              ),
      );
      await tester.pumpAndSettle();
      await open;
    }
    expect(backend.made, [
      ['@u:s'],
    ]);
    expect(_at(router), '/bc/rooms/!dm%3As');
  });

  Future<void> wait(WidgetTester tester) async {
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
  }

  Future<void> open(WidgetTester tester, String room) async {
    await BareChatBackend().startSync();
    addTearDown(BareChatBackend().stopSync);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCChatView(roomId: room),
      ),
    );
    await wait(tester);
  }

  Future<void> close(WidgetTester tester) async {
    BareChatBackend().stopSync();
    await tester.pumpWidget(const SizedBox());
    await wait(tester);
  }

  testWidgets('before the list is loaded a failed chat offers to try again', (
    tester,
  ) async {
    await open(tester, '!gone:s');
    expect(ChatFinders.roomUnavailable, findsNothing);
    expect(
      find.descendant(
        of: find.byType(ChatLoadError),
        matching: find.bySubtype<TextButton>(),
      ),
      findsOneWidget,
    );
    await close(tester);
  });

  testWidgets('a chat the user does not have says so, until it appears', (
    tester,
  ) async {
    backend.answers = true;
    await open(tester, '!gone:s');
    expect(ChatFinders.roomUnavailable, findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ChatLoadError),
        matching: find.bySubtype<TextButton>(),
      ),
      findsNothing,
    );
    backend.synced = [BCRoom('!gone:s', name: 'g')];
    await wait(tester);
    expect(ChatFinders.roomUnavailable, findsNothing);
    expect(find.byType(ChatLoadError), findsNothing);
    await close(tester);
  });

  testWidgets('an invite is not an unavailable chat', (tester) async {
    BareChatBackend().syncStoreForTest.merge([
      BCRoom('!in:s', name: 'i', membership: BCMembership.invite),
    ]);
    backend.answers = true;
    await open(tester, '!in:s');
    expect(ChatFinders.roomUnavailable, findsNothing);
    await close(tester);
  });
}
