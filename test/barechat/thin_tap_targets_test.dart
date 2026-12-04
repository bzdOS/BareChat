// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Thin tap targets in the chat view: date divider non-interactive.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/semantics.dart';

class _ThinBackend implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => null;
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult([
    BCEvent(
      r'$a',
      senderId: '@bob:localhost',
      body: 'm1',
      messageType: 'm.text',
      eventType: 'm.room.message',
      originServerTs: DateTime.now().millisecondsSinceEpoch,
    ),
    BCEvent(
      r'$b',
      senderId: '@bob:localhost',
      body: 'm2',
      messageType: 'm.text',
      eventType: 'm.room.message',
      originServerTs: DateTime.now().millisecondsSinceEpoch - 2 * 86400000,
    ),
  ], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Room', memberCount: 2, isEncrypted: false);
  @override
  Future<List<BCRoom>> getRooms() async => [
    BCRoom('!r:localhost', name: 'Room', memberCount: 2, isEncrypted: false),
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
  setUp(() => BareChatBackend.injectTestBackend(_ThinBackend()));
  tearDown(BareChatBackend.resetBackend);

  testWidgets('date divider has no tap action', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: '!r:localhost'),
      ),
    );
    for (var i = 0; i < 10; i++)
      await tester.pump(const Duration(milliseconds: 120));

    final l10n = L10n.of(tester.element(find.byType(BCChatView)));
    final root = rootSemanticsNodeOf(tester);
    final tappableDates = <String>[];
    bool isDateLabel(String s) =>
        s == l10n.today ||
        s == l10n.yesterday ||
        RegExp(r'^[0-9]{1,2}\.[0-9]{1,2}\.[0-9]{4}$').hasMatch(s);
    void walk(SemanticsNode n) {
      final d = n.getSemanticsData();
      if (d.hasAction(SemanticsAction.tap) && isDateLabel(d.label)) {
        tappableDates.add(d.label);
      }
      n.visitChildren((c) {
        walk(c);
        return true;
      });
    }

    walk(root);
    // ignore: avoid_print
    print('TAPPABLE_DATE_NODES: $tappableDates');
    expect(tappableDates, isEmpty);
  });

  testWidgets('unread jump FAB, when present, is at least 48x48', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: '!r:localhost'),
      ),
    );
    for (var i = 0; i < 10; i++)
      await tester.pump(const Duration(milliseconds: 120));
    final scrollable = find.byType(Scrollable).first;
    await tester.fling(scrollable, const Offset(0, -500), 1000);
    await tester.pumpAndSettle();
    for (var i = 0; i < 5; i++)
      await tester.pump(const Duration(milliseconds: 120));

    final root = rootSemanticsNodeOf(tester);
    final fabs = <SemanticsNode>[];
    void walk(SemanticsNode n) {
      final d = n.getSemanticsData();
      final r = n.rect;
      if (d.hasAction(SemanticsAction.tap) &&
          r.top < 80 &&
          r.width > 40 &&
          r.width < 200) {
        fabs.add(n);
      }
      n.visitChildren((c) {
        walk(c);
        return true;
      });
    }

    walk(root);
    // ignore: avoid_print
    print('FAB_NODES: ${fabs.length}');
    expect(
      fabs,
      isNotEmpty,
      reason: 'unread-jump FAB must appear after scrolling up',
    );
    for (final f in fabs) {
      final r = f.rect;
      final dpr = tester.view.devicePixelRatio;
      expect(r.width / dpr, greaterThanOrEqualTo(48.0));
      expect(r.height / dpr, greaterThanOrEqualTo(48.0));
    }
  });

  testWidgets('unencrypted banner row is not tappable or is at least 48dp', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: '!r:localhost'),
      ),
    );
    for (var i = 0; i < 10; i++)
      await tester.pump(const Duration(milliseconds: 120));

    final l10n = L10n.of(tester.element(find.byType(BCChatView)));
    final root = rootSemanticsNodeOf(tester);
    final bannerNodes = <SemanticsNode>[];
    void walk(SemanticsNode n) {
      final d = n.getSemanticsData();
      if (d.label.contains(l10n.chatViewUnencryptedBannerText))
        bannerNodes.add(n);
      n.visitChildren((c) {
        walk(c);
        return true;
      });
    }

    walk(root);
    // ignore: avoid_print
    print('BANNER_NODES: ${bannerNodes.length}');
    expect(bannerNodes, isNotEmpty, reason: 'unencrypted banner must render');
    for (final b in bannerNodes) {
      final d = b.getSemanticsData();
      if (d.hasAction(SemanticsAction.tap)) {
        final r = b.rect;
        final dpr = tester.view.devicePixelRatio;
        expect(r.width / dpr, greaterThanOrEqualTo(48.0));
        expect(r.height / dpr, greaterThanOrEqualTo(48.0));
      }
    }
    expect(tester.takeException(), isNull);
  });
}
