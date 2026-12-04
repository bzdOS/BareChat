// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-PLAT: chat_view header controls (avatar, room name, topic) must expose
// a tap target of at least 48 logical px in height (Material minimum).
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

class _HeaderBackend implements MatrixBackend {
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
  Future<BCRoom?> getRoom(String roomId) async => BCRoom(
    roomId,
    name: 'Test Room',
    topic: 'resnap topic',
    memberCount: 2,
    isEncrypted: false,
  );
  @override
  Future<List<BCRoom>> getRooms() async => [
    BCRoom(
      '!r:localhost',
      name: 'Test Room',
      topic: 'resnap topic',
      memberCount: 2,
      isEncrypted: false,
    ),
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
  setUp(() => BareChatBackend.injectTestBackend(_HeaderBackend()));
  tearDown(BareChatBackend.resetBackend);

  testWidgets('chat_view header controls have tap target height >= 48', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: '!r:localhost'),
      ),
    );
    for (var i = 0; i < 40; i++)
      await tester.pump(const Duration(milliseconds: 120));

    final root = rootSemanticsNodeOf(tester);
    final found = <String, Size>{};
    bool walk(SemanticsNode n) {
      final d = n.getSemanticsData();
      final label = d.label;
      if (label != null) {
        if (label.startsWith('Room avatar')) {
          found['avatar'] = Size(n.rect.width, n.rect.height);
        } else if (label.startsWith('Room settings:')) {
          found['title'] = Size(n.rect.width, n.rect.height);
        } else if (label.startsWith('Room topic:')) {
          found['topic'] = Size(n.rect.width, n.rect.height);
        }
      }
      n.visitChildren(walk);
      return true;
    }

    walk(root);

    for (final key in ['avatar', 'title']) {
      expect(
        found.containsKey(key),
        isTrue,
        reason: 'missing semantics node for $key',
      );
      expect(
        found[key]!.height,
        greaterThanOrEqualTo(48.0),
        reason: '$key height ${found[key]!.height} < 48',
      );
    }
    if (found.containsKey('topic')) {
      expect(
        found['topic']!.height,
        greaterThanOrEqualTo(48.0),
        reason: 'topic height ${found['topic']!.height} < 48',
      );
    }
  });
}
