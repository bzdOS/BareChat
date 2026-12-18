// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Headless auth-logout harness for the 0.6 release readiness check.
//
// Not a mocked transition. A real BareChat Rust core logs a throwaway account
// in to the configured test homeserver and runs the real sync loop. The app's
// device is then invalidated server-side from a different session, so the core
// sees a real 401 M_UNKNOWN_TOKEN on sync. The real session-end router drives
// the sign-in screen. Only two untracked artifacts are written: scenario.log
// (what was observed, including the semantics id of the sign-in button) and
// trace.txt (the count-only perf-trace lines with auth_lost and signin_shown).
//
// Required env: BARECHAT_HS, BC377_USER, BC377_PASS, BC377_ARTIFACTS.
// Proxy env is cleared by the caller before every run.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:barechat/barechat/features/session_end_router.dart';
import 'package:barechat/barechat/perf_trace.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart' as cfg;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test/barechat/support/finders.g.dart';
import '../../test/mocks/mock_matrix_backend.dart';

Future<Map<String, dynamic>> _jsonCall(
  String method,
  String url, {
  String? token,
  Object? body,
}) async {
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  final req = await client.openUrl(method, Uri.parse(url));
  req.headers.set('Accept', 'application/json');
  if (token != null) req.headers.set('Authorization', 'Bearer $token');
  var raw = '';
  if (body != null) {
    final bytes = utf8.encode(jsonEncode(body));
    req.headers.set('Content-Type', 'application/json');
    req.contentLength = bytes.length;
    req.add(bytes);
  }
  final resp = await req.close();
  raw = await utf8.decoder.bind(resp).join();
  client.close();
  return <String, dynamic>{
    'status': resp.statusCode,
    'body': raw.isEmpty ? <String, dynamic>{} : jsonDecode(raw),
  };
}

/// Issue a real session on the stand, which the app then imports by access
/// token. Returns the token, user id and device id the core will use.
Future<Map<String, String>> _issueSession(
    String hs, String user, String pass, String deviceId) async {
  final login = await _jsonCall('POST', '$hs/_matrix/client/v3/login',
      body: <String, dynamic>{
        'type': 'm.login.password',
        'user': user,
        'password': pass,
        'device_id': deviceId,
      });
  final body = login['body'] as Map;
  final token = body['access_token'] as String?;
  if (token == null) {
    throw StateError('stand login failed: ${login['status']} $login');
  }
  return <String, String>{
    'token': token,
    'userId': body['user_id'] as String,
    'deviceId': body['device_id'] as String? ?? deviceId,
  };
}

/// Revoke that token on the stand itself. The core's next sync then receives
/// a real 401 M_UNKNOWN_TOKEN from the homeserver.
Future<int> _revokeSession(String hs, String token) async {
  final r = await _jsonCall('POST', '$hs/_matrix/client/v3/logout',
      token: token, body: <String, dynamic>{});
  return r['status'] as int;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final env = Platform.environment;
  final hs = env['BARECHAT_HS'] ?? '';
  final user = env['BC377_USER'] ?? '';
  final pass = env['BC377_PASS'] ?? '';
  final artifacts = env['BC377_ARTIFACTS'] ?? 'artifacts-377';

  final observed = <String>[];

  void record(String line) {
    observed.add(line);
    File('$artifacts/scenario.log')
        .writeAsStringSync('$line\n', mode: FileMode.append);
  }

  Future<void> writeTrace(String dir) async {
    final merged = <String>[];
    for (final name in <String>[
      'perf-trace.jsonl',
      'perf-trace-watchdog.jsonl'
    ]) {
      final f = File('$dir/$name');
      if (f.existsSync()) merged.addAll(f.readAsLinesSync());
    }
    merged.sort();
    await File('$dir/trace.txt').writeAsString('${merged.join('\n')}\n');
  }

  setUp(() {
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues(<String, Object>{});
    // ignore: invalid_use_of_visible_for_testing_member
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
  });

  testWidgets('sign-in screen is found by semantics id, not by label',
      (tester) async {
    await cfg.AppSettings.init(loadWebConfigFile: false);
    final mock = MockMatrixBackend();
    when(() => mock.discoverHomeserver(any()))
        .thenAnswer((_) async => 'https://example.org');
    // ignore: invalid_use_of_visible_for_testing_member
    BareChatBackend.injectTestBackend(mock);
    // ignore: invalid_use_of_visible_for_testing_member
    addTearDown(BareChatBackend.resetBackend);

    final handle = tester.ensureSemantics();
    tester.view.physicalSize = const Size(400, 1400);
    tester.view.devicePixelRatio = 1.0;
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BCLogin(),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    expect(LoginFinders.signIn, findsOneWidget);
    record('screen.by.id=login.sign-in');
    handle.dispose();
  });

  test('real stand 401 on sync leaves auth_lost and signin_shown in the trace',
      () async {
    expect(hs, isNotEmpty, reason: 'BARECHAT_HS');
    expect(user, isNotEmpty, reason: 'BC377_USER');
    expect(pass, isNotEmpty, reason: 'BC377_PASS');

    final dir = Directory(artifacts)..createSync(recursive: true);
    final store = Directory('${dir.path}/store');
    if (store.existsSync()) store.deleteSync(recursive: true);
    store.createSync(recursive: true);

    await cfg.AppSettings.init(loadWebConfigFile: false);
    // ignore: invalid_use_of_visible_for_testing_member
    BareChatBackend.resetBackend();
    // flutter_test installs a mock HttpOverrides; the stand calls must use
    // real sockets or they answer 400 from the test's fake client.
    HttpOverrides.global = null;

    // Trace first: every auth line after this point is from the real core.
    await PerfTrace.start(dir.path);
    record('trace.started=true');

    final bc = BareChatBackend();
    try {
      await bc.init(dbPath: store.path);
      expect(bc.isInitialized, isTrue);
      record('core.init=true');

      final session = await _issueSession(hs, user, pass, 'BC377HARNESS');
      await bc.loginWithAccessToken(hs, session['userId']!,
          session['deviceId']!, session['token']!);
      expect(bc.isLoggedIn, isTrue);
      record('login.access-token=true');

      final uc = SyncUseCase(bc.backend);
      final ended = Completer<String>();
      final sub = routeOnSessionEnd(
        signal: uc.onSessionEnded,
        endSession: () async {
          await bc.wipeStore();
          await bc.logout();
          PerfTrace.authEvent('logout_done', param: '401');
        },
        goToSignIn: () {
          PerfTrace.authEvent('signin_shown');
          if (!ended.isCompleted) ended.complete('goToSignIn');
        },
        goToSignInKeepAccount: (end) {
          PerfTrace.authEvent('signin_shown');
          if (!ended.isCompleted) ended.complete('goToSignInKeepAccount');
        },
      );

      uc.start(fromLogin: true);

      var synced = false;
      for (var i = 0; i < 90 && !synced; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        synced = uc.hasSynced;
      }
      record('first.sync=$synced');
      expect(synced, isTrue, reason: 'no real sync answer from $hs');

      final rc = await _revokeSession(hs, session['token']!);
      record('stand.logout.http=$rc');
      expect(rc, 200, reason: 'stand did not revoke the token');

      final endPath = await ended.future.timeout(const Duration(seconds: 120),
          onTimeout: () => 'timeout');
      record('session.end.path=$endPath');
      expect(endPath, isNot('timeout'));

      await Future<void>.delayed(const Duration(milliseconds: 800));
      await sub.cancel();
      uc.stop();
    } finally {
      // ignore: invalid_use_of_visible_for_testing_member
      await PerfTrace.stop();
      // ignore: invalid_use_of_visible_for_testing_member
      BareChatBackend.resetBackend();
    }

    await writeTrace(dir.path);

    final lines = File('${dir.path}/trace.txt')
        .readAsLinesSync()
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['k'] == 'auth')
        .toList();
    final authLost = lines.where((m) => m['call'] == 'auth_lost').toList();
    final signin = lines.where((m) => m['call'] == 'signin_shown').toList();
    expect(authLost, isNotEmpty, reason: lines.toString());
    expect(signin, isNotEmpty, reason: lines.toString());
  }, timeout: const Timeout(Duration(minutes: 6)));
}
