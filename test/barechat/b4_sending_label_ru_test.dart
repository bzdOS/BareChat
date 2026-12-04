// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Linux scenario defect 3b: a message that is still being sent shows a
// "Sending" label in the chat view. It must follow the app locale, not be an
// English literal. Lives in its own file because a chat view that depends on a
// sync only renders in a process where no earlier test has run a sync.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:barechat/l10n/l10n_ru.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _app(Widget home, {String locale = 'en'}) => MaterialApp(
      locale: locale == 'en' ? null : Locale(locale),
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: home,
    );

/// Locale loading is deferred and does not finish under fake async by itself:
/// give it time until [f] shows up, so no assertion passes on a blank first
/// frame.
Future<void> _until(WidgetTester tester, Finder f) async {
  for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(f, findsWidgets, reason: 'screen never rendered');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
    BareChatBackend.enableTestMode();
  });

  testWidgets(
      '3b. a message still being sent shows the Sending label in Russian, not English',
      (tester) async {
    const roomId = '!sending:localhost';
    BareChatBackend.injectTestBackend(_SendingBackend(roomId));
    addTearDown(BareChatBackend.resetBackend);
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
        _app(const BCChatView(roomId: roomId), locale: 'ru'));
    await BareChatBackend().startSync();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    BareChatBackend().stopSync();
    await tester.pump(const Duration(seconds: 2));
    await _until(tester, find.text(L10nRu().chatViewSendingEllipsis));
    // The app-bar subtitle prefix and the strip under it both read Russian;
    // a hardcoded English prefix would show through here.
    expect(find.textContaining(L10nEn().chatViewSendingEllipsis), findsNothing);
  });
}

/// A backend whose one room holds a single outgoing event that is still being
/// sent, so the chat view shows its "Sending…" label.
class _SendingBackend implements MatrixBackend {
  _SendingBackend(this.roomId);
  final String roomId;
  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => BCSyncResult('b1', rooms: [
        BCRoom(roomId,
            name: 'Room',
            membership: BCMembership.join,
            memberCount: 2,
            latestEventTime: 1700000000000)
      ]);
  @override
  Future<BCMessagesResult> getMessages(String roomId,
          {String? from, int limit = 30}) async =>
      BCMessagesResult([
        BCEvent(r'$a',
            senderId: '@me:localhost',
            body: 'one',
            messageType: 'm.text',
            eventType: 'm.room.message',
            originServerTs: 1700000000003,
            status: BCEventStatus.sending),
      ], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Room', memberCount: 2, isEncrypted: false);
  @override
  Future<List<BCRoom>> getRooms() async =>
      [BCRoom(roomId, name: 'Room', memberCount: 2, isEncrypted: false)];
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
  Future<void> setTyping(String roomId, bool typing) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
