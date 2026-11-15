// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// After the app returns from the background the first sync requests fail on
// dead sockets. That is not proof the network is down, so the "Sending
// disabled · offline" banner must not flash right after the return; a real
// outage that outlasts the grace period must still show it.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!resume-offline:localhost';

/// First poll succeeds, every later one fails (the network goes away).
class _LossyBackend implements MatrixBackend {
  int _calls = 0;
  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async {
    _calls++;
    if (_calls == 1) return BCSyncResult('batch1', rooms: const []);
    throw Exception('network down');
  }

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult(const [], end: '');
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });

  Future<void> advance(WidgetTester tester, int seconds) async {
    for (var i = 0; i < seconds * 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  testWidgets('no offline banner right after returning from the background', (
    tester,
  ) async {
    BareChatBackend.injectTestBackend(_LossyBackend());
    await BareChatBackend().startSync();
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCChatView(roomId: _roomId),
      ),
    );
    const banner = 'Sending disabled · offline';
    await advance(tester, 8);
    expect(find.text(banner), findsWidgets, reason: 'precondition: real loss');

    for (final st in const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      binding.handleAppLifecycleStateChanged(st);
    }
    await advance(tester, 1);
    expect(find.text(banner), findsNothing, reason: 'just resumed');
    await advance(tester, 10);
    expect(find.text(banner), findsNothing, reason: 'still inside the grace');

    await advance(tester, 15);
    expect(find.text(banner), findsWidgets, reason: 'a real outage returns');

    await tester.pumpWidget(const SizedBox());
    BareChatBackend.resetBackend();
  });
}
