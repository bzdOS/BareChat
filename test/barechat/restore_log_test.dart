// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Property: every way the start-up session restore can fail logs one distinct
// line naming the reason, and success logs "restore: ok". No line carries a
// secret.
import 'dart:io';

import 'package:barechat/barechat/domain/store_key.dart';
import 'package:barechat/barechat/app/restore_log.dart';
import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

class _NoKeyStoreKeys extends StoreKeyService {
  _NoKeyStoreKeys() : super(storage: const FlutterSecureStorage());
  @override
  Future<String?> existingKeyFor(String dbPath) async => null;
}

class _OkStoreKeys extends StoreKeyService {
  _OkStoreKeys() : super(storage: const FlutterSecureStorage());
  @override
  Future<String> keyFor(String dbPath, {String Function(int n)? randomB64}) async =>
      'AAAA';
  @override
  Future<String?> existingKeyFor(String dbPath) async => 'AAAA';
}

class _ThrowingStoreKeys extends StoreKeyService {
  _ThrowingStoreKeys() : super(storage: const FlutterSecureStorage());
  @override
  Future<String> keyFor(String dbPath, {String Function(int n)? randomB64}) async =>
      throw StateError('boom');
}

class _Backend extends MockMatrixBackend {
  _Backend({this.encrypted = false, this.failInit = false, this.loggedIn = false});
  final bool encrypted;
  final bool failInit;
  final bool loggedIn;
  @override
  bool get isLoggedIn => loggedIn;
  @override
  Future<void> init({String? dbPath, required StoreKey storeKey}) async {
    if (failInit) throw Exception('cannot open sqlite');
  }

  @override
  Future<BCStoreState> storeState(String dbPath) async =>
      BCStoreState(exists: encrypted, encrypted: encrypted, needsMigration: false);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late List<String> lines;
  late String db;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    dir = Directory.systemTemp.createTempSync('restorelog_');
    db = dir.path;
    lines = <String>[];
    restoreLogSink = lines.add;
    BareChatBackend.enableTestMode();
    BareChatBackend().storeKeys = _OkStoreKeys();
  });
  tearDown(() {
    BareChatBackend.resetBackend();
    BareChatBackend.disableTestMode();
    BareChatBackend().storeKeys = StoreKeyService();
    dir.deleteSync(recursive: true);
  });

  Future<void> initWith(_Backend b) async {
    BareChatBackend.injectTestBackend(b);
    await BareChatBackend().init(dbPath: db);
  }

  test('session.json absent', () async {
    await initWith(_Backend());
    expect(lines.any((l) => l == 'restore: session.json absent path=$db/session.json'), isTrue, reason: '$lines');
  });

  test('session.json unreadable', () async {
    Directory('$db/session.json').createSync();
    final l = sessionFileFailureLine(db)!;
    expect(l, startsWith('restore: session.json unreadable path=$db/session.json'));
  });

  test('session.json unparseable, secret not logged', () async {
    File('$db/session.json').writeAsStringSync('{"access_token":"SECRETTOKEN" oops');
    await initWith(_Backend());
    final l = lines.firstWhere((l) => l.startsWith('restore: session.json unparseable path='), orElse: () => 'none: $lines');
    expect(l, 'restore: session.json unparseable path=$db/session.json');
    expect(lines.join('\n'), isNot(contains('SECRETTOKEN')));
  });

  test('store key absent', () async {
    BareChatBackend().storeKeys = _NoKeyStoreKeys();
    await expectLater(initWith(_Backend(encrypted: true)), throwsStateError);
    expect(lines, contains('restore: store key absent path=$db'));
  });

  test('store key unavailable', () async {
    BareChatBackend().storeKeys = _ThrowingStoreKeys();
    final noLinuxSessionBus =
        Platform.isLinux && (Platform.environment['DBUS_SESSION_BUS_ADDRESS']?.isEmpty ?? true);
    if (noLinuxSessionBus) {
      // On Linux without a session bus the backend falls back to an
      // unencrypted store (prod behavior) but still logs the unavailable key.
      await initWith(_Backend());
    } else {
      await expectLater(initWith(_Backend()), throwsA(isA<StoreKeyUnavailableException>()));
    }
    expect(lines, contains('restore: store key unavailable path=$db error=StateError'));
  });

  test('store open failed', () async {
    await expectLater(initWith(_Backend(failInit: true)), throwsException);
    expect(lines.any((l) => l == 'restore: store open failed path=$db error=Exception: cannot open sqlite'), isTrue, reason: '$lines');
  });

  test('client build failed (session.json present, core not logged in)', () async {
    File('$db/session.json').writeAsStringSync('{}');
    await initWith(_Backend());
    expect(lines.any((l) => l.startsWith('restore: client build failed path=$db ')), isTrue, reason: '$lines');
  });

  test('server refused the token', () {
    expect(restoreTokenRefusedLine, 'restore: server refused the token');
  });

  test('any other error carries its message', () {
    expect(restoreOtherErrorLine(db, 'weird'), 'restore: failed path=$db error=weird');
  });

  test('success logs restore: ok', () async {
    File('$db/session.json').writeAsStringSync('{}');
    await initWith(_Backend(loggedIn: true));
    expect(lines, contains('restore: ok'));
  });
}
