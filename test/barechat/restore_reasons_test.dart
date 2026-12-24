// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Property: every way a relaunch can end without a restored session leaves
// one `restore:` line naming the reason, and a network failure never drops the
// session. Each test asserts the logged line AND the resulting state.
import 'dart:async';
import 'dart:io';

import 'package:barechat/barechat/domain/store_key.dart';
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/app/account_store_path.dart';
import 'package:barechat/barechat/app/restore_log.dart';
import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/domain/core_log_source.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/startup.dart';
import 'package:barechat/barechat/startup_error_app.dart';
import 'package:barechat/config/routes.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

class _Keys extends StoreKeyService {
  _Keys(this.onRead) : super(storage: const FlutterSecureStorage());
  final Future<String?> Function() onRead;
  @override
  Future<String> keyFor(String dbPath, {String Function(int n)? randomB64}) async =>
      'AAAA';
  @override
  Future<String?> existingKeyFor(String dbPath) => onRead();
}

class _Backend extends MockMatrixBackend implements SessionEndedSource {
  _Backend({this.encrypted = false, this.loggedIn = false, this.syncError, this.ended = false});
  final bool encrypted;
  final bool loggedIn;
  final Object? syncError;
  final bool ended;
  @override
  bool get isLoggedIn => loggedIn;
  @override
  bool get sessionEnded => ended;
  @override
  Future<void> init({String? dbPath, required StoreKey storeKey}) async {}
  @override
  Future<BCStoreState> storeState(String dbPath) async =>
      BCStoreState(exists: encrypted, encrypted: encrypted, needsMigration: false);
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async {
    if (syncError != null) throw syncError!;
    return null;
  }

  @override
  Future<List<BCRoom>> getRooms() async => [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late String db;
  late List<String> lines;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    dir = Directory.systemTemp.createTempSync('restorereasons_');
    db = '${dir.path}/barechat.db';
    lines = <String>[];
    restoreLogSink = lines.add;
    BareChatBackend.enableTestMode();
    BareChatBackend().storeKeys = _Keys(() async => 'AAAA');
  });
  tearDown(() {
    BareChatBackend.resetBackend();
    BareChatBackend.disableTestMode();
    BareChatBackend().storeKeys = StoreKeyService();
    BareChatBackend().coreLogReader = null;
    BareChatBackend().storeKeyTimeout = kStoreKeyBudget;
    dir.deleteSync(recursive: true);
  });

  Future<void> initWith(_Backend b) async {
    BareChatBackend.injectTestBackend(b);
    await BareChatBackend().init(dbPath: db);
  }

  test('secure storage threw while reading the key of an encrypted store', () async {
    BareChatBackend().storeKeys = _Keys(() async => throw StateError('vault locked'));
    Object? thrown;
    try {
      await initWith(_Backend(encrypted: true));
    } catch (e) {
      thrown = e;
    }
    expect(thrown, isA<StoreKeyUnavailableException>());
    expect(lines, contains('restore: store key unavailable path=$db error=StateError'));
    // Resulting screen: the specific store-key message, not a generic one.
    final screen = startupErrorFor(thrown!, () {}) as StartupErrorApp;
    expect(screen.storeKeyUnavailable, isTrue);
    expect(BareChatBackend().isLoggedIn, isFalse);
  });

  test('secure storage never answers: bounded, named reason', () async {
    BareChatBackend().storeKeyTimeout = const Duration(milliseconds: 50);
    BareChatBackend().storeKeys = _Keys(() => Completer<String?>().future);
    Object? thrown;
    try {
      await initWith(_Backend(encrypted: true));
    } catch (e) {
      thrown = e;
    }
    expect(thrown, isA<StoreKeyUnavailableException>());
    expect((thrown! as StoreKeyUnavailableException).timedOut, isTrue);
    expect(lines, contains('restore: store key unavailable path=$db error=TimeoutException'));
  });

  test('a start-up step that throws is logged before the error screen', () async {
    final w = await runStartupSteps([() async => throw const FileSystemException('gone')], () {});
    expect(w, isA<StartupErrorApp>());
    expect(lines, contains('restore: startup step failed error=FileSystemException'));
  });

  test('a start-up step that times out is logged before the error screen', () async {
    final w = await runStartupSteps([
      () => startupStep(() => Completer<void>().future, timeout: const Duration(milliseconds: 20)),
    ], () {});
    expect(w, isA<StartupErrorApp>());
    expect(lines, contains('restore: startup step failed error=TimeoutException'));
  });

  test('active account store missing: logged, primary store opened', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'accounts': ['@a:h\u0001https://h\u0001${dir.path}/barechat_new_gone.db'],
      'active_account': 0,
    });
    expect(await resolveStartupDbPath(dir.path), '${dir.path}/barechat.db');
    expect(
      lines,
      contains('restore: active account store missing path=${dir.path}/barechat_new_gone.db (falling back to ${dir.path}/barechat.db)'),
    );
  });

  test('active account index outside the list: logged, primary store opened', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'accounts': ['@a:h\u0001https://h\u0001${dir.path}/barechat_new_x.db'],
      'active_account': 3,
    });
    expect(await resolveBackgroundDbPath(dir.path), '${dir.path}/barechat.db');
    expect(lines, contains('restore: active account index 3 outside 1 account(s) (using primary store)'));
  });

  test("the core's own failure reason is mirrored into the Dart log", () async {
    BareChatBackend().coreLogReader = (_) => [
      CoreLogLine(1, '2026-12-02T10:00:00Z  INFO barechat_core: unrelated'),
      CoreLogLine(
        2,
        '2026-12-02T10:00:01Z  WARN barechat_core: restore: store open failed path=$db error=database is locked',
      ),
    ];
    File(db.replaceFirst('barechat.db', 'x')).createSync();
    await initWith(_Backend());
    expect(lines, contains('restore: core says store open failed path=$db error=database is locked'));
    expect(lines.where((l) => l.contains('unrelated')), isEmpty);
    expect(BareChatBackend().isLoggedIn, isFalse);
  });

  testWidgets('network down at start-up: session kept, offline line, no sign-in', (tester) async {
    await initWith(_Backend(loggedIn: true, syncError: const SocketException('Network is unreachable')));
    var ended = 0;
    BareChatBackend().onSessionEnded.listen((_) => ended++);
    await BareChatBackend().startSync();
    await tester.pump(const Duration(milliseconds: 1600));
    BareChatBackend().stopSync();
    expect(
      lines.where((l) => l.startsWith('restore: session kept, first sync failed (offline?) error=SocketException')),
      hasLength(1),
      reason: '$lines',
    );
    expect(ended, 0);
    expect(BareChatBackend().isLoggedIn, isTrue);
    expect(startupRoute(BareChatBackend().isLoggedIn), '/bc/rooms');
  });

  testWidgets('token refused by the server: logged, session end signalled', (tester) async {
    await initWith(_Backend(loggedIn: true, ended: true));
    var ended = 0;
    BareChatBackend().onSessionEnded.listen((_) => ended++);
    await BareChatBackend().startSync();
    await tester.pump(const Duration(milliseconds: 1600));
    BareChatBackend().stopSync();
    expect(lines, contains(restoreTokenRefusedLine));
    expect(ended, 1);
  });

  test('signed out start-up logs why the form is shown', () {
    expect(startupRoute(false), '/bc/login');
    expect(lines, [restoreSignInShownLine]);
    lines.clear();
    expect(startupRoute(true), '/bc/rooms');
    expect(lines, isEmpty);
  });

  test('signed out start-up after "continue without an account": the shell, and the line says why', () {
    expect(startupRoute(false, localMode: true), '/bc/local');
    expect(lines, [restoreLocalModeShownLine]);
    lines.clear();
    // A session wins: the choice is spent once an account is signed in.
    expect(startupRoute(true, localMode: true), '/bc/rooms');
    expect(lines, isEmpty);
  });

  test('no line carries a secret', () async {
    BareChatBackend().storeKeys = _Keys(() async => throw StateError('SECRETKEY123'));
    await initWith(_Backend(encrypted: true)).catchError((_) {});
    expect(lines.join('\n'), isNot(contains('SECRETKEY123')));
  });
}
