// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// While the account is being switched the screens of the one that is leaving
// are still up, and its core is already released. An action taken there must
// not reach that core, and must say that it was not done.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:barechat/barechat/domain/store_key.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';

import '../mocks/mock_matrix_backend.dart';

class _SwitchingBackend extends MockMatrixBackend {
  Completer<void>? opening;
  Completer<void>? wiping;

  @override
  Future<void> wipeStore(String dbPath) async => wiping?.future;
  final sent = <String>[];

  @override
  Future<void> init({String? dbPath, required StoreKey storeKey}) async =>
      opening?.future;

  @override
  Future<void> leaveRoom(String roomId) async => sent.add('leave');
  @override
  Future<void> kickUser(String r, String u, {String? reason}) async =>
      sent.add('kick');
  @override
  Future<void> banUser(String r, String u, {String? reason}) async =>
      sent.add('ban');
  @override
  Future<void> redact(String r, String e, {String? reason}) async =>
      sent.add('redact');
}

List<Future<void> Function()> _actions(BareChatBackend b) => [
  () => b.leaveRoom('!r:localhost'),
  () => b.kickUser('!r:localhost', '@u:localhost'),
  () => b.banUser('!r:localhost', '@u:localhost'),
  () => b.redact('!r:localhost', r'$e'),
];

class _Screen extends StatefulWidget {
  const _Screen();
  @override
  State<_Screen> createState() => _ScreenState();
}

class _ScreenState extends State<_Screen> with ErrorHandler<_Screen> {
  @override
  Widget build(BuildContext context) => const Scaffold();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() {
    BareChatBackend.disableTestMode();
    BareChatBackend.resetBackend();
  });

  test('the four actions do not reach the core being replaced', () async {
    final mock = _SwitchingBackend();
    BareChatBackend.enableTestMode();
    BareChatBackend.injectTestBackend(mock);
    final backend = BareChatBackend();
    mock.opening = Completer<void>();
    // The switch has released the old core and is opening the next store.
    final switching = backend.init();
    for (final action in _actions(backend)) {
      await expectLater(action(), throwsA(isA<SessionClosedError>()));
    }
    expect(mock.sent, isEmpty);
    mock.opening!.complete();
    // What follows the store's opening needs more of a core than this mock is.
    await switching.then((_) {}, onError: (Object _) {});
  });

  test('nor the core a sign-out has released', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('bc_signout');
    addTearDown(() => dir.deleteSync(recursive: true));
    final mock = _SwitchingBackend()..wiping = Completer<void>();
    BareChatBackend.enableTestMode();
    BareChatBackend.injectTestBackend(mock);
    final backend = BareChatBackend();
    await backend
        .init(dbPath: '${dir.path}/store')
        .then((_) {}, onError: (Object _) {});
    await backend.leaveRoom('!r:localhost');
    expect(mock.sent, ['leave'], reason: 'the session is bound');
    mock.sent.clear();
    // Signed out on the server, or ended by it: the core is released and the
    // store is being erased.
    final wiping = backend.wipeStore();
    for (final action in _actions(backend)) {
      await expectLater(action(), throwsA(isA<SessionClosedError>()));
    }
    expect(mock.sent, isEmpty);
    mock.wiping!.complete();
    await wiping.then((_) {}, onError: (Object _) {});
  });

  testWidgets('the screen says the action was not done', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: Locale('ru'),
        home: _Screen(),
      ),
    );
    await tester.pumpAndSettle();
    tester
        .state<_ScreenState>(find.byType(_Screen))
        .showError(const SessionClosedError(), label: 'X');
    await tester.pump();
    final said = tester.widget<SnackBar>(find.byType(SnackBar)).content as Text;
    expect(said.data, contains('Не выполнено'));
    expect(said.data, isNot(contains('Exception')));
  });
}
