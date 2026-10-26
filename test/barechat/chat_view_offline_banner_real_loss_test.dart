import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!offline-banner:localhost';

class _InitialErrorBackend implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => throw Exception('network down');
  @override
  Future<BCMessagesResult> getMessages(String roomId, {String? from, int limit = 30}) async =>
      BCMessagesResult(const [], end: '');
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LossyBackend implements MatrixBackend {
  int _calls = 0;
  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async {
    _calls++;
    if (_calls == 1) {
      return BCSyncResult('batch1', rooms: const []);
    }
    throw Exception('network down');
  }
  @override
  Future<BCMessagesResult> getMessages(String roomId, {String? from, int limit = 30}) async =>
      BCMessagesResult(const [], end: '');
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });

  testWidgets('no banner when the first sync fails (initial window)', (tester) async {
    BareChatBackend.injectTestBackend(_InitialErrorBackend());
    await BareChatBackend().startSync();

    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BCChatView(roomId: _roomId),
    ));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('Sending disabled · offline'), findsNothing);
    BareChatBackend.resetBackend();
  });

  testWidgets('banner shows on a real loss after a successful sync', (tester) async {
    BareChatBackend.injectTestBackend(_LossyBackend());
    await BareChatBackend().startSync();

    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BCChatView(roomId: _roomId),
    ));
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('Sending disabled · offline'), findsWidgets);
    BareChatBackend.resetBackend();
  });
}