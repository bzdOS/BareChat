// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// E2EE banner semantics node must not cover the whole screen.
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

class _UnencBackend implements MatrixBackend {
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
  }) async => BCMessagesResult(const [], end: '');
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
  setUp(() => BareChatBackend.injectTestBackend(_UnencBackend()));
  tearDown(BareChatBackend.resetBackend);

  testWidgets('banner node is not full-screen and Got it is tappable >=48', (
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
    for (var i = 0; i < 20; i++)
      await tester.pump(const Duration(milliseconds: 120));

    final l10n = L10n.of(tester.element(find.byType(BCChatView)));
    final root = rootSemanticsNodeOf(tester);
    final bannerNodes = <SemanticsNode>[];
    final gotItNodes = <SemanticsNode>[];
    void walk(SemanticsNode n) {
      final d = n.getSemanticsData();
      if (d.label.contains(l10n.chatViewUnencryptedBannerText))
        bannerNodes.add(n);
      if (d.label.contains(l10n.chatViewGotIt)) gotItNodes.add(n);
      n.visitChildren((c) {
        walk(c);
        return true;
      });
    }

    walk(root);
    // ignore: avoid_print
    print(
      'BANNER_NODES: ${bannerNodes.length} GOTIT_NODES: ${gotItNodes.length}',
    );

    expect(bannerNodes, isNotEmpty, reason: 'unencrypted banner must render');
    for (final b in bannerNodes) {
      final r = b.rect;
      final dpr = tester.view.devicePixelRatio;
      expect(r.height / dpr, lessThan(800.0));
    }
    expect(gotItNodes, isNotEmpty, reason: 'Got it button must render');
    for (final g in gotItNodes) {
      final d = g.getSemanticsData();
      final r = g.rect;
      final dpr = tester.view.devicePixelRatio;
      expect(d.hasAction(SemanticsAction.tap), isTrue);
      expect(r.width / dpr, greaterThanOrEqualTo(48.0));
      expect(r.height / dpr, greaterThanOrEqualTo(48.0));
    }
    expect(tester.takeException(), isNull);
  });
}
