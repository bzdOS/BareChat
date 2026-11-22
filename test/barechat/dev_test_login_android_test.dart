// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The Android half of the automated-login hook (dev_test_login.dart):
// a launched Android app inherits no environment, so the JSON file
// naming the login is carried by a launch intent extra, read
// natively and handed over the im.barechat/test_login method
// channel. On the host VM a `flutter test` runs on is never
// Android, so these tests drive the hook through that channel with
// the testLoginOnAndroid seam standing in for Platform.isAndroid,
// and assert on the one observable effect that matters: whether the
// backend's login was called, and with what.
//
// The first Android case is the red-on-revert pin: with the Android
// adaptation removed, no launch extra is ever read, no login reaches
// the backend, and it fails.
//
// The credentials below live in a documentation range (203.0.113.7)
// and are not real ones — the hook's whole point is that real ones
// stay in the operator's file on the device, never in the repo.
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/features/dev_test_login.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('im.barechat/test_login');
  final originalPlatformProbe = testLoginOnAndroid;
  String? extraPath;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    BareChatBackend.enableTestMode();
    extraPath = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'getLoginJsonPath');
          return extraPath;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    testLoginOnAndroid = originalPlatformProbe;
    testLoginEnvironment = () => Platform.environment;
    BareChatBackend.resetBackend();
    BareChatBackend.disableTestMode();
    AccountManager().disposeBackgroundSessionsForTest();
  });

  /// Writes a login JSON outside the repo (the hook's contract: the
  /// file lives wherever the operator put it, never in the tree) and
  /// removes it when the test ends.
  File writeLoginJson(String user, String password) {
    final file =
        File(
          '${Directory.systemTemp.path}/bc_test_login_'
          '${DateTime.now().microsecondsSinceEpoch}_$user.json',
        )..writeAsStringSync(
          jsonEncode(<String, String>{
            'homeserver': 'http://203.0.113.7:8448',
            'user': user,
            'password': password,
          }),
        );
    addTearDown(file.deleteSync);
    return file;
  }

  // The desktop branch runs first on purpose: it is the only one
  // that starts from an empty account registry, and the account a
  // successful login registers stays in the singleton for the rest
  // of this file's process (the app's own startup order, mirrored).
  test('the desktop path still reads the environment variable', () async {
    // testLoginOnAndroid keeps its production value for this host —
    // Platform.isAndroid, false on the test VM — so the hook takes
    // the desktop branch, exactly as an unwrapped launch does. The
    // environment comes through the seam: Platform.environment is
    // unmodifiable on the test VM, so the variable is planted in a
    // substitute map that holds exactly this one name.
    final loginFile = writeLoginJson('auto-desktop', 'not-a-credential');
    testLoginEnvironment = () => <String, String>{
      kTestLoginEnvVar: loginFile.path,
    };

    final backend = MockMatrixBackend();
    backend.fakeLogin('auto-desktop', 'http://203.0.113.7:8448');
    when(() => backend.login(any(), any(), any())).thenAnswer((_) async {});
    when(
      () => backend.syncStart(since: any(named: 'since')),
    ).thenAnswer((_) async {});
    BareChatBackend.injectTestBackend(backend);

    final signedIn = await runTestLoginIfRequested();

    expect(signedIn, isTrue);
    verify(
      () => backend.login(
        'http://203.0.113.7:8448',
        'auto-desktop',
        'not-a-credential',
      ),
    ).called(1);
  });

  test('a launch extra naming a JSON file signs the app in', () async {
    testLoginOnAndroid = () => true;
    final loginFile = writeLoginJson('auto', 'not-a-credential');
    extraPath = loginFile.path;

    final backend = MockMatrixBackend();
    when(() => backend.login(any(), any(), any())).thenAnswer((_) async {});
    when(
      () => backend.syncStart(since: any(named: 'since')),
    ).thenAnswer((_) async {});
    BareChatBackend.injectTestBackend(backend);

    final signedIn = await runTestLoginIfRequested();

    expect(signedIn, isTrue);
    verify(
      () =>
          backend.login('http://203.0.113.7:8448', 'auto', 'not-a-credential'),
    ).called(1);
    // The account registry is a singleton that lives for this whole
    // file's process, so the assertion is on membership, not count:
    // the signed-in account is registered, so a later launch
    // restores it instead of showing the login screen.
    expect(
      AccountManager().accounts.any(
        (a) => a.homeserver == 'http://203.0.113.7:8448',
      ),
      isTrue,
    );
  });

  test(
    'a launch with no extra is inert: nothing is read, nothing is sent',
    () async {
      testLoginOnAndroid = () => true;
      // extraPath stays null — what an ordinary launch answers.
      final accountsBefore = AccountManager().accounts.length;

      final backend = MockMatrixBackend();
      when(() => backend.login(any(), any(), any())).thenAnswer((_) async {});
      BareChatBackend.injectTestBackend(backend);

      final signedIn = await runTestLoginIfRequested();

      expect(signedIn, isFalse);
      verifyNever(() => backend.login(any(), any(), any()));
      // Order-independent form of "no account was added": the count
      // is whatever earlier tests in this file left in the singleton.
      expect(AccountManager().accounts.length, accountsBefore);
    },
  );

  test(
    'a malformed JSON file fails to the login screen, visibly, not silently',
    () async {
      testLoginOnAndroid = () => true;
      final badFile =
          File(
            '${Directory.systemTemp.path}/bc_test_login_'
            '${DateTime.now().microsecondsSinceEpoch}_bad.json',
          )..writeAsStringSync(
            '{"homeserver": "http://203.0.113.7:8448", '
            '"user": "auto"',
          ); // truncated: no closing brace, no password
      addTearDown(badFile.deleteSync);
      extraPath = badFile.path;

      final backend = MockMatrixBackend();
      when(() => backend.login(any(), any(), any())).thenAnswer((_) async {});
      BareChatBackend.injectTestBackend(backend);

      final signedIn = await runTestLoginIfRequested();

      expect(signedIn, isFalse);
      verifyNever(() => backend.login(any(), any(), any()));
    },
  );
}
