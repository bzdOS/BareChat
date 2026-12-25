// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// An empty open chat: the header subtitle stands under the room name, the
// microphone sits inside the composer frame, and the empty state says one
// thing once (no second encryption line, no hints for other screens).
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

const _roomId = '!r:localhost';
const _roomName = 'scn-21-room-name';

class _Backend implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<void> setTyping(String roomId, bool typing) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => BCSyncResult('b', rooms: const []);
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult(const [], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: _roomName, memberCount: 1, isEncrypted: false);
  @override
  Future<List<BCRoom>> getRooms() async => [
    BCRoom(_roomId, name: _roomName, memberCount: 1, isEncrypted: false),
  ];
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
  Future<String?> decryptMedia(String jobId, String fileJson) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });

  Future<void> pumpChat(WidgetTester tester) async {
    BareChatBackend.injectTestBackend(_Backend());
    await BareChatBackend().startSync();
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.windows),
        locale: const Locale('ru'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCChatView(roomId: _roomId),
      ),
    );
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    tester.takeException();
    addTearDown(() => BareChatBackend.resetBackend());
  }

  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    BareChatBackend.resetBackend();
    await tester.pump(const Duration(seconds: 60));
  }

  tearDown(BareChatBackend.resetBackend);

  group('empty open chat', () {
    testWidgets('23: the header subtitle stands under the room name', (
      tester,
    ) async {
      await pumpChat(tester);
      final title = tester.getRect(
        find.byKey(ChatKeys.chatHeaderRoomName),
      );
      final sub = tester.getRect(
        find.byKey(ChatKeys.chatHeaderSubtitle),
      );
      expect((sub.left - title.left).abs(), lessThanOrEqualTo(1.0));
      expect(sub.top, greaterThanOrEqualTo(title.bottom - 1));
      await leave(tester);
    });

    testWidgets('23b: name and subtitle are one tap area of at least 48dp', (
      tester,
    ) async {
      await pumpChat(tester);
      final name = find.byKey(ChatKeys.chatHeaderRoomName);
      final sub = find.byKey(ChatKeys.chatHeaderSubtitle);
      final area = find.ancestor(of: name, matching: find.byType(InkWell));
      expect(area, findsOneWidget);
      expect(
        find.descendant(of: area, matching: sub),
        findsOneWidget,
        reason: 'the subtitle belongs to the same tap area as the name',
      );
      final r = tester.getRect(area);
      expect(r.height, greaterThanOrEqualTo(48));
      await leave(tester);
    });

    testWidgets('24: the microphone lies wholly inside the composer frame', (
      tester,
    ) async {
      await pumpChat(tester);
      final mic = tester.getRect(findGlyph(BCIcons.mic));
      final frames = <Rect>[
        for (final e in tester.elementList(
          find.ancestor(
            of: find.byType(BCInputBar),
            matching: find.byType(DecoratedBox),
          ),
        ))
          if ((e.widget as DecoratedBox).decoration is BoxDecoration &&
              ((e.widget as DecoratedBox).decoration as BoxDecoration).border
                  is Border)
            tester.getRect(find.byElementPredicate((x) => x == e)),
      ];
      expect(frames, isNotEmpty, reason: 'the frame must be found');
      final frame = frames.first;
      expect(mic.left, greaterThanOrEqualTo(frame.left + 1));
      expect(mic.right, lessThanOrEqualTo(frame.right - 1));
      expect(mic.top, greaterThanOrEqualTo(frame.top + 1));
      expect(mic.bottom, lessThanOrEqualTo(frame.bottom - 1));
      await leave(tester);
    });

    testWidgets('25: member count is declined and encryption is said once', (
      tester,
    ) async {
      await pumpChat(tester);
      expect(find.textContaining('содержит'), findsNothing);
      expect(find.text('В комнате 1 участник'), findsOneWidget);
      expect(find.textContaining('не защищено сквозным'), findsNothing);
      expect(find.textContaining('сквозным шифрованием'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('26: the empty state is a title and one hint line', (
      tester,
    ) async {
      await pumpChat(tester);
      expect(
        find.text('Сообщений пока нет — поздоровайтесь!'),
        findsOneWidget,
      );
      expect(find.text('Введите сообщение ниже'), findsOneWidget);
      expect(find.textContaining('Ctrl+F'), findsNothing);
      expect(find.textContaining('каталог'), findsNothing);
      await leave(tester);
    });
  });
}
