// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Logging out must not be able to take the whole app down with it.
//
// Reproduced on a Linux desktop capture: the logout path calls
// `BareChatBackend.wipeStore`, which drops the live backend handle BEFORE it
// drops the at-rest key. Dropping the key goes through the platform's secure
// storage, and on a machine with no secret service (libsecret) that call
// throws a PlatformException nobody was expecting. The exception leaves
// `wipeStore` before the re-open step, so the backend handle stays null for
// the rest of the session — and the next chat view that is built reads
// `BareChatBackend().backend` in its field initialisers, which is a hard null
// check. The result is a red screen the moment a room is opened after a
// logout that had already been reported as done.
//
// Two halves, each reproducible on its own:
//   1. the wipe itself completes even when the secure storage refuses, and
//   2. a chat view still builds when there is no backend behind it.
//
// What this deliberately does NOT do is fix the missing secret service: that
// is an environment/UX decision of its own. A logout on such a machine may
// leave the at-rest key behind — the log line says so. Crashing the app over
// it is never the right answer.
import 'dart:io';

import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!logout-wipe:localhost';

/// A secure-storage platform whose `delete` fails the way the desktop secret
/// service does: a PlatformException carrying libsecret's own code, from the
/// platform channel, before anything in Dart can see it coming.
class _NoSecretServicePlatform extends TestFlutterSecureStoragePlatform {
  _NoSecretServicePlatform(super.data);

  @override
  Future<void> delete({
    required String key,
    required Map<String, String> options,
  }) async {
    throw PlatformException(
      code: 'Libsecret',
      message: 'No such interface org.freedesktop.secrets',
    );
  }
}

/// A backend whose sync never yields anything, so an open room is quiet.
class _QuietBackend implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';

  @override
  Future<BCSyncResult?> syncPoll() async => null;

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
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });

  tearDown(() {
    BareChatBackend.resetBackend();
    BareChatBackend.disableTestMode();
  });

  testWidgets(
    'a logout whose secure-storage delete throws still finishes the wipe',
    (tester) async {
      // The same gate the other suites that touch libbarechat_core.so use.
      if (!RustSdkBackend().isAvailable) {
        markTestSkipped('libbarechat_core.so not built; skipping wipe test');
        return;
      }
      // The machine this was captured on: no secret service, so dropping the
      // at-rest key comes back as a PlatformException from the channel.
      FlutterSecureStoragePlatform.instance = _NoSecretServicePlatform(
        <String, String>{'store_key_for_the_session': 'a-real-looking-key'},
      );
      final tempDir = Directory.systemTemp.createTempSync('barechat_wipe_');
      addTearDown(() {
        try {
          tempDir.deleteSync(recursive: true);
        } catch (_) {}
      });
      final dbPath = '${tempDir.path}/store';
      final backend = BareChatBackend();
      backend.storeKeys = StoreKeyService(
        storage: const FlutterSecureStorage(),
      );
      // A store on disk is opened and wiped on background isolates, which the
      // test's fake clock never answers.
      await tester.runAsync(() => backend.init(dbPath: dbPath));
      expect(backend.isInitialized, isTrue, reason: 'the session never opened');

      // Watch what the app says while it wipes: a swallowed storage failure
      // that logs nothing is a failure that hides.
      final logs = <String>[];
      final realPrint = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message != null) logs.add(message);
      };
      // Restored below rather than in a tear-down: the binding's end-of-test
      // invariant check refuses a test that left a foundation debug var
      // changed.

      // The step under test. Before the fix this threw PlatformException
      // (Libsecret, No such interface org.freedesktop.secrets) out of the
      // secure-storage delete and left _backend null for the rest of the run.
      await tester.runAsync(backend.wipeStore);
      debugPrint = realPrint;

      // The refusal was reported rather than passed off as a clean wipe.
      expect(
        logs.where((l) => l.contains('at-rest key') && l.contains('Libsecret')),
        isNotEmpty,
        reason: 'a key that could not be dropped must be reported, not hidden',
      );
      // The session was re-opened against the same path, so the next login
      // starts empty instead of inheriting the previous account's state —
      // and, just as importantly, so the rest of the app still has a backend
      // to talk to.
      expect(
        backend.isInitialized,
        isTrue,
        reason: 'wipeStore left no backend behind after a storage failure',
      );
      expect(backend.dbPath, dbPath);
    },
  );

  testWidgets('a chat view builds with no backend behind it', (tester) async {
    // What the machine is left in after that wipe failed: no backend. A room
    // that gets opened anyway must not be able to produce a red screen.
    BareChatBackend.injectTestBackend(_QuietBackend());
    BareChatBackend.resetBackend();
    expect(BareChatBackend().isInitialized, isFalse);

    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // Before the fix this threw
    // "Null check operator used on a null value" while the state object was
    // being constructed, before a single frame was rendered.
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCChatView(roomId: _roomId),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    expect(tester.takeException(), isNull);
    expect(find.byType(MaterialApp), findsOneWidget);
  });
}
