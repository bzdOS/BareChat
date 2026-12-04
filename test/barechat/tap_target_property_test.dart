// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Property test: all known chat-view tap targets must be at least 48x48.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/foundation.dart';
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
  // Focus lands in the composer field, whose listener reports typing.
  @override
  Future<void> setTyping(String roomId, bool typing) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _targetLabels = [
  '@bob:localhost — tap to view profile',
  // The single-row composer (9c09f7de) keeps three row buttons: Emoji and
  // stickers (Stickers is its menu entry, 5b49ef5b), Attach a file and
  // Formatting (Self-destruct is its menu entry). Paste image is the field's
  // context-menu item, not a row button.
  'Emoji and stickers',
  'Attach a file',
  'Formatting',
  'Back to rooms',
  'Room avatar — open room settings',
  'Search messages',
  // Voice call left the header row for the room-options menu (11b6bb3c).
  'Room options',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });
  setUp(() => BareChatBackend.injectTestBackend(_ThinBackend()));
  tearDown(BareChatBackend.resetBackend);

  testWidgets('composer tap targets are at least 48dp', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: '!r:localhost'),
      ),
    );
    for (var i = 0; i < 10; i++)
      await tester.pump(const Duration(milliseconds: 120));

    final root = rootSemanticsNodeOf(tester);
    final found = <String>[];
    final small = <String>[];
    void walk(SemanticsNode n) {
      final d = n.getSemanticsData();
      final r = n.rect;
      if (d.hasAction(SemanticsAction.tap) &&
          _targetLabels.any((l) => d.label.contains(l.split(' — ').first))) {
        found.add(d.label);
        if (r.width < 48 || r.height < 48) {
          small.add('${d.label} ${r.width}x${r.height}');
        }
      }
      n.visitChildren((c) {
        walk(c);
        return true;
      });
    }

    walk(root);
    // ignore: avoid_print
    print('FOUND: ${found.length} SMALL: ${small.length}');
    for (final label in _targetLabels) {
      expect(
        found.any((f) => f.contains(label.split(' — ').first)),
        isTrue,
        reason: 'target "$label" must be present',
      );
    }
    debugDefaultTargetPlatformOverride = null;
    expect(small, isEmpty, reason: 'all tap targets must be >=48dp');
  });
}
