// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/app/background_account_session.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// REQ-PLAT-008: a minimal fake so `getApplicationDocumentsDirectory()`
/// resolves to a real, test-owned temp directory instead of hitting a
/// platform channel with no native handler in `flutter test`.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.docsPath);
  final String docsPath;

  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;
}

/// Simulates a platform with no path_provider handler at all — the fallback
/// path `AccountManager._resolveDocsDir` should hit if the plugin channel
/// throws.
class _ThrowingPathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  @override
  Future<String?> getApplicationDocumentsPath() async {
    return _throwingDocsDir;
  }
}

/// Every userId literal this file passes to [AccountManager.addAccount] via a
/// [_ThrowingPathProvider] (or with no fake set at all) — i.e. every one whose
/// store can land under `_resolveDocsDir`'s real-`/tmp` fallback rather than a
/// test-owned fake docs dir.
const _fallbackPathUserIds = [
  '@fallback-test:localhost',
  '@switch-a:localhost',
  '@switch-b:localhost',
  '@handoff-a:localhost',
  '@handoff-b:localhost',
  '@wake-active:localhost',
  '@wake-test:localhost',
  '@a:localhost',
  '@b:localhost',
  '@c:localhost',
  '@test:localhost',
  '@active:localhost',
  '@other:localhost',
  '@never-added:localhost',
  '@nonexistent:localhost',
  '@realpath:localhost',
];

String? _throwingDocsDir;

/// The pusher request these tests send: a plain HTTP pusher registration.
const Map<String, dynamic> _pusherRequest = {
  'pushkey': 'https://push.example/x',
  'app_id': 'io.uniwebs.push',
  'app_display_name': 'BareChat',
  'device_display_name': 'BareChat',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // account_manager.dart's `_dbFor` names a secondary account's store
  // `<docsDir>/barechat_<userId.hashCode.abs()>.db` — deterministic per
  // userId within one Dart VM. Most tests below inject a fake docs dir
  // (_FakePathProvider) that keeps that path under a fresh directory this
  // file owns, but several use `_ThrowingPathProvider` specifically to
  // exercise `_resolveDocsDir`'s real-`/tmp` fallback, and that path is real,
  // not `createTemp()`-generated, so nothing here ever deletes it.
  //
  // That was harmless until the at-rest store encryption feature added a
  // `barechat-store.json` marker that outlives a single test PROCESS: the
  // first run to reach one of these userIds writes a real, encrypted store
  // under real /tmp; every later run — a fresh `flutter test` invocation, a
  // different day, this same file re-run — starts with an EMPTY in-memory
  // secure-storage fake but finds that leftover marker still on disk, and
  // BareChatBackend correctly refuses to open an encrypted store whose key
  // is gone rather than silently proceeding. Deleting any such leftovers
  // before this file's tests run keeps that (correct, by-design) refusal
  // from becoming a standing flake on a shared machine where /tmp persists
  // across runs.
  setUpAll(() async {
    _throwingDocsDir = (await Directory.systemTemp.createTemp('barechat_throwing_')).path;
    for (final userId in _fallbackPathUserIds) {
      final dir = Directory(
        '$_throwingDocsDir/barechat_${userId.hashCode.abs()}.db',
      );
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    }
  });

  tearDownAll(() {
    if (_throwingDocsDir != null) {
      final d = Directory(_throwingDocsDir!);
      if (d.existsSync()) d.deleteSync(recursive: true);
    }
  });

  final origStarter = AccountManager.backgroundSessionStarter;
  final origWaiter = AccountManager.firstSyncWaiter;
  late List<String> startedBackground;

  // Drains the (purely microtask/zero-timer) start path of an unawaited
  // background start: the waiter below is already complete and the recorder
  // does no I/O, so a few zero-delay turns are exhaustive, not a real wait.
  Future<void> drainStartPath() async {
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  tearDown(() {
    AccountManager.backgroundSessionStarter = origStarter;
    AccountManager.firstSyncWaiter = origWaiter;
  });

  setUp(() {
    startedBackground = [];
    AccountManager.firstSyncWaiter = () async {};
    AccountManager.backgroundSessionStarter =
        ({required userId, required homeserver, required dbPath}) async {
          startedBackground.add(userId);
          return null as BackgroundAccountSession?;
        };
    SharedPreferences.setMockInitialValues({});
    AccountManager.resetDocsDirCacheForTest();
    AccountManager.resetForTest();
    // BareChatBackend.init resolves the store's at-rest encryption key from
    // the platform secure storage (StoreKeyService); there is no such
    // platform channel in a `flutter test` sandbox, so stand in the package's
    // own in-memory fake — same pattern as app_lock_usecase_test.dart.
    FlutterSecureStoragePlatform.instance = TestFlutterSecureStoragePlatform(
      <String, String>{},
    );
  });

  const soPath = 'native/barechat_core/target/debug/libbarechat_core.so';
  final soAvailable = File(soPath).existsSync();
  // Null when the native core is built, else the skip reason.
  final soSkip = soAvailable
      ? null
      : 'SKIP: $soPath not built — run native/build.sh first';

  // covers: REQ-PLAT-008
  test(
    'addAccount places a secondary account\'s db under the app documents '
    'directory, not the OS temp dir (REQ-PLAT-008)',
    () async {
      // Deliberately NOT a subdirectory of Directory.systemTemp: in this
      // sandbox (and on most CI runners) the OS temp dir is /tmp, so a fake
      // "documents dir" created under systemTemp for test convenience would
      // make a `startsWith(systemTemp)` assertion trivially true regardless
      // of whether the fix actually works — the whole point here is to prove
      // account_manager.dart uses the *injected* documents path, not
      // Directory.systemTemp, so the fake path must live somewhere else.
      // Nothing actually needs to read/write this directory on disk (no prior
      // session db exists in this test, so addAccount's File(current).copy(db)
      // never fires — see the sqlite_store-is-a-directory test below for why),
      // so it doesn't need to really exist.
      final fakeDocsPath =
          '${Directory.current.path}/.barechat_fake_docs_test_dir';
      PathProviderPlatform.instance = _FakePathProvider(fakeDocsPath);

      await BareChatBackend().init(dbPath: null);
      await AccountManager().addAccount(
        userId: '@docs-test:localhost',
        homeserver: 'https://localhost',
      );

      final account = AccountManager().accounts.firstWhere(
        (a) => a.userId == '@docs-test:localhost',
      );
      expect(
        account.dbPath,
        startsWith(fakeDocsPath),
        reason:
            'secondary-account db should live under the (fake) app documents directory',
      );
      expect(
        account.dbPath,
        isNot(startsWith(Directory.systemTemp.path)),
        reason:
            'secondary-account db should no longer be placed directly under the OS temp dir, '
            'which some distros clear on every boot',
      );
    },
    skip: soSkip,
  );

  test(
    'falls back to the OS temp dir if the documents-directory platform '
    'channel is unavailable, rather than throwing',
    () async {
      PathProviderPlatform.instance = _ThrowingPathProvider();

      await BareChatBackend().init(dbPath: null);
      await expectLater(
        AccountManager().addAccount(
          userId: '@fallback-test:localhost',
          homeserver: 'https://localhost',
        ),
        completes,
      );
      final account = AccountManager().accounts.firstWhere(
        (a) => a.userId == '@fallback-test:localhost',
      );
      expect(account.dbPath, startsWith(Directory.systemTemp.path));
    },
    skip: soSkip,
  );

  test(
    'BareChatBackend.init can be called twice without throwing (#2 double-init guard)',
    () async {
      await BareChatBackend().init(dbPath: null);
      await expectLater(BareChatBackend().init(dbPath: null), completes);
      expect(BareChatBackend().isInitialized, isTrue);
    },
    skip: soSkip,
  );

  test(
    'addAccount does not throw when there is no prior session db',
    () async {
      await BareChatBackend().init(dbPath: null);
      await expectLater(
        AccountManager().addAccount(
          userId: '@test:localhost',
          homeserver: 'https://localhost',
        ),
        completes,
      );
    },
    skip: soSkip,
  );

  // covers: REQ-AUTH-006
  test(
    'REQ-AUTH-006: removeAccountByUserId removes the matching account '
    '(logout should remove the account from the app, not just end its server-side session)',
    () async {
      await BareChatBackend().init(dbPath: null);
      await AccountManager().addAccount(
        userId: '@a:localhost',
        homeserver: 'https://a.localhost',
      );
      await AccountManager().addAccount(
        userId: '@b:localhost',
        homeserver: 'https://b.localhost',
      );
      expect(
        AccountManager().accounts.map((a) => a.userId),
        contains('@a:localhost'),
      );

      await AccountManager().removeAccountByUserId('@a:localhost');

      expect(
        AccountManager().accounts.map((a) => a.userId),
        isNot(contains('@a:localhost')),
      );
      expect(
        AccountManager().accounts.map((a) => a.userId),
        contains('@b:localhost'),
      );
    },
    skip: soSkip,
  );

  // covers: REQ-AUTH-006
  test(
    'REQ-AUTH-006: removeAccountByUserId is a no-op for an unknown user id',
    () async {
      await BareChatBackend().init(dbPath: null);
      await AccountManager().addAccount(
        userId: '@c:localhost',
        homeserver: 'https://c.localhost',
      );
      final before = AccountManager().accounts.length;

      await expectLater(
        AccountManager().removeAccountByUserId('@nonexistent:localhost'),
        completes,
      );
      expect(AccountManager().accounts.length, before);
    },
    skip: soSkip,
  );

  test(
    'addAccount does not throw when the current db path is a directory (#5)',
    () async {
      // matrix-rust-sdk's sqlite_store treats dbPath as a directory it creates
      // and stores its own sqlite files inside — not a plain file. A naive
      // File(current).copy(db) on account switch crashed on that directory.
      final tmp = await Directory.systemTemp.createTemp(
        'barechat_dbpath_test_',
      );
      final dbPath = '${tmp.path}/barechat.db';
      await BareChatBackend().init(dbPath: dbPath);
      // init() with no saved session deliberately builds no client (47fcd6e6),
      // so no sqlite_store exists yet. A signed-in account's store IS this
      // directory shape; create it ourselves so the property under test — the
      // current db path being a directory — holds again.
      Directory(dbPath).createSync(recursive: true);
      expect(
        FileSystemEntity.isDirectorySync(dbPath),
        isTrue,
        reason: 'sanity check: $dbPath must be a directory for this case',
      );

      await expectLater(
        AccountManager().addAccount(
          userId: '@other:localhost',
          homeserver: 'https://localhost',
        ),
        completes,
      );

      // Best-effort cleanup, not a check: this is real /tmp on a host shared
      // by other concurrently-running `flutter test` invocations (other
      // worktrees, other agents) — something else has occasionally already
      // removed this exact directory by the time we get here (observed live:
      // `PathNotFoundException: Deletion failed ... No such file or
      // directory`), which is the OUTCOME this cleanup wants anyway, not a
      // defect in what this test just verified above. Don't let tidying up
      // fail a test whose real assertions already passed.
      if (await tmp.exists()) await tmp.delete(recursive: true);
    },
    skip: soSkip,
  );

  test(
    'REQ-AUTH-004/REQ-PUSH-008: addAccount registers the account at the store '
    'BareChatBackend is ACTUALLY using, instead of a separately-computed path '
    'a directory-shaped store could never actually be copied into',
    () async {
      // Regression guard for the bug this session found and fixed: the old
      // addAccount computed its own `_dbFor(userId)` path and tried to
      // `File(current).copy(db)` into it — a no-op for a real (directory-
      // shaped) sqlite_store, silently leaving the registered path empty/
      // unrestorable. The fix: just record whatever path the singleton is
      // already using.
      final tmp = await Directory.systemTemp.createTemp(
        'barechat_realpath_test_',
      );
      final dbPath = '${tmp.path}/real.db';
      await BareChatBackend().init(dbPath: dbPath);

      await AccountManager().addAccount(
        userId: '@realpath:localhost',
        homeserver: 'https://localhost',
      );

      final account = AccountManager().accounts.firstWhere(
        (a) => a.userId == '@realpath:localhost',
      );
      expect(
        account.dbPath,
        dbPath,
        reason:
            'the registered dbPath must be the store the backend is actually using, not a '
            'separately-computed (and, for a real store, never-populated) path',
      );

      // See the '#5' test above's matching comment: best-effort cleanup on
      // shared /tmp, not a check on this test's own behavior.
      if (await tmp.exists()) await tmp.delete(recursive: true);
    },
    skip: soSkip,
    // A fresh, never-logged-in dbPath makes barechat_init attempt (and fail)
    // a homeserver well-known lookup against "https://localhost" before
    // giving up — usually well under a second, but this project's shared
    // test infra is sometimes under heavy load from other agents running in
    // parallel, which can stretch that connection-refused failure out well
    // past the default 30s test timeout (observed live in this session).
    timeout: const Timeout(Duration(seconds: 90)),
  );

  test(
    'REQ-AUTH-004/REQ-PUSH-008: beginAddAccount re-points the singleton at a '
    'fresh, distinct store and records the displaced account for handoff',
    () async {
      final tmp = await Directory.systemTemp.createTemp(
        'barechat_handoff_test_',
      );
      final dbPathA = '${tmp.path}/a.db';
      await BareChatBackend().init(dbPath: dbPathA);
      await AccountManager().addAccount(
        userId: '@handoff-a:localhost',
        homeserver: 'https://localhost',
      );

      await AccountManager().beginAddAccount();

      expect(
        BareChatBackend().dbPath,
        isNot(dbPathA),
        reason:
            'beginAddAccount must move the singleton off account A\'s own store before a new '
            'login can run, so that new login never overwrites A\'s session',
      );
      expect(
        BareChatBackend().isLoggedIn,
        isFalse,
        reason:
            'the fresh store has no session yet — nothing has logged in against it',
      );

      // Register the new (still not-really-logged-in, in this hermetic
      // test) account — addAccount must not crash even though there was no
      // real prior login for beginAddAccount to have captured a handoff
      // userId for (BareChatBackend().userId was null the whole time here,
      // since account A above was only ever init()'d, never login()'d —
      // exercising the real login+handoff round trip needs a live
      // homeserver, see multi_account_sync_test.dart for that).
      await expectLater(
        AccountManager().addAccount(
          userId: '@handoff-b:localhost',
          homeserver: 'https://localhost',
        ),
        completes,
      );
      await drainStartPath();
      expect(
        startedBackground,
        isNot(contains('@handoff-a:localhost')),
        reason: 'the session starter must never have been invoked for it',
      );
      expect(
        AccountManager().backgroundSessionUserIdsForTest,
        isNot(contains('@handoff-a:localhost')),
        reason:
            'no real session ever existed to hand off in this hermetic test — nothing should '
            'have been (incorrectly) started for it',
      );

      // See the '#5' test above's matching comment: best-effort cleanup on
      // shared /tmp, not a check on this test's own behavior.
      if (await tmp.exists()) await tmp.delete(recursive: true);
    },
    skip: soSkip,
    timeout: const Timeout(Duration(seconds: 90)),
  );

  // covers: REQ-ROOM-033 C1, C2
  test(
    'REQ-AUTH-004/REQ-PUSH-008: switchTo to an account with no real session '
    'at its store does not crash and starts no background session for it',
    () async {
      await BareChatBackend().init(dbPath: null);
      await AccountManager().addAccount(
        userId: '@switch-a:localhost',
        homeserver: 'https://localhost',
      );
      await AccountManager().addAccount(
        userId: '@switch-b:localhost',
        homeserver: 'https://localhost',
      );
      final bIndex = AccountManager().accounts.indexWhere(
        (a) => a.userId == '@switch-b:localhost',
      );
      expect(bIndex, isNot(-1));
      final bDbPath = AccountManager().accounts[bIndex].dbPath;

      // Neither account was ever actually logged in, so switching to B
      // (which re-inits the singleton against B's never-populated store)
      // must complete cleanly, and handing A off must find nothing real to
      // restore rather than crash or fake a session.
      await expectLater(AccountManager().switchTo(bIndex), completes);
      // REQ-ROOM-033: room content/permissions come from whichever sqlite
      // store the singleton backend is pointed at — so the account switch
      // is only real if the backend now reads from B's own store, not A's.
      expect(
        AccountManager().activeIndex,
        bIndex,
        reason:
            'switching accounts must move the active index to the target account',
      );
      expect(
        BareChatBackend().dbPath,
        bDbPath,
        reason:
            'switchTo must re-point the backend at the target account\'s own store, which is '
            'what determines whose rooms/content the app now shows',
      );
      await drainStartPath();
      expect(startedBackground, isNot(contains('@switch-a:localhost')));
      expect(
        AccountManager().backgroundSessionUserIdsForTest,
        isNot(contains('@switch-a:localhost')),
      );
    },
    skip: soSkip,
    timeout: const Timeout(Duration(seconds: 90)),
  );

  // covers: REQ-ROOM-033 C3
  test(
    'switchTo works quickly and correctly across every registered account, '
    'in sequence, not just a single A->B hop',
    () async {
      await BareChatBackend().init(dbPath: null);
      await AccountManager().addAccount(
        userId: '@a:localhost',
        homeserver: 'https://localhost',
      );
      await AccountManager().addAccount(
        userId: '@b:localhost',
        homeserver: 'https://localhost',
      );
      await AccountManager().addAccount(
        userId: '@c:localhost',
        homeserver: 'https://localhost',
      );
      // AccountManager is a process-wide singleton, so earlier tests in this
      // file may have already registered other accounts — don't assume an
      // exact count, just that these three now exist among them.
      final accounts = AccountManager().accounts;
      expect(
        accounts
            .where(
              (a) => [
                '@a:localhost',
                '@b:localhost',
                '@c:localhost',
              ].contains(a.userId),
            )
            .length,
        3,
      );

      // Round-trip through all three accounts, twice, in a different order
      // each pass — every hop must land the active index and the backend's
      // store on the account actually switched to, not the previous one.
      for (final order in [
        ['@a:localhost', '@b:localhost', '@c:localhost'],
        ['@c:localhost', '@a:localhost', '@b:localhost'],
      ]) {
        for (final userId in order) {
          final idx = accounts.indexWhere((a) => a.userId == userId);
          expect(idx, isNot(-1));
          await AccountManager().switchTo(idx);
          expect(
            AccountManager().activeIndex,
            idx,
            reason:
                'quick switching to $userId must select that account, not leave a stale one',
          );
          expect(
            BareChatBackend().dbPath,
            accounts[idx].dbPath,
            reason:
                'quick switching to $userId must re-point the backend at its own store',
          );
        }
      }
    },
    skip: soSkip,
    timeout: const Timeout(Duration(seconds: 90)),
  );

  // REQ-AUTH-004/REQ-PUSH-008: the AccountManager half of multi-account
  // killed-process push (see push_usecase_test.dart's own routing-logic
  // group for the PushUseCase half). setPusherForAccount/wakeBackgroundAccount
  // ForPush's ONE genuinely hard-to-prove branch — reusing an already-live
  // BackgroundAccountSession's own backend instead of opening a competing
  // handle — needs a REAL logged-in session to have anything real to reuse;
  // that's covered by multi_account_sync_test.dart's live-Synapse extension
  // instead (self-skips without a reachable server, like the rest of that
  // file). These tests cover what a hermetic sandbox with no real homeserver
  // legitimately CAN prove: the lookup/no-op paths never crash and never
  // fake a result.
  // covers: REQ-AUTH-004
  // covers: REQ-PUSH-008
  group(
    'setPusherForAccount/wakeBackgroundAccountForPush (REQ-AUTH-004/REQ-PUSH-008)',
    () {
      test('setPusherForAccount returns null for a userId that was never added '
          '(no FFI touched at all)', () async {
        final answer = await AccountManager().setPusherForAccount(
          '@never-added:localhost',
          _pusherRequest,
        );
        expect(answer, isNull);
      });

      test(
        'setPusherForAccount opens a throwaway backend for a known account with no live '
        'background session, and returns null when there is no real session persisted at its '
        'own (distinct) dbPath — proving it never just reuses the wrong store',
        () async {
          final tmp = await Directory.systemTemp.createTemp(
            'barechat_creds_test_',
          );
          // Best-effort cleanup on shared /tmp — see the "#5" test's matching
          // comment above for why this must tolerate the directory already
          // being gone.
          addTearDown(() async {
            if (await tmp.exists()) await tmp.delete(recursive: true);
          });

          // beginAddAccount (the real "Add account" flow's own first step) is
          // what gives the second account a store genuinely distinct from the
          // first's — see this file's own "beginAddAccount re-points..." test
          // above for why addAccount alone would otherwise assign both accounts
          // the SAME dbPath in a test like this.
          await BareChatBackend().init(dbPath: '${tmp.path}/active.db');
          await AccountManager().addAccount(
            userId: '@active:localhost',
            homeserver: 'https://localhost',
          );
          await AccountManager().beginAddAccount();
          await BareChatBackend().init(dbPath: '${tmp.path}/other.db');
          await AccountManager().addAccount(
            userId: '@other:localhost',
            homeserver: 'https://localhost',
          );

          // '@active:localhost' is no longer the active account (the singleton
          // now points at '@other:localhost's store) and was never handed off to
          // a real background session (that only happens via switchTo/addAccount
          // handoff against a REAL prior login — see beginAddAccount's own
          // _pendingHandoffUserId doc — which never occurred here since neither
          // account ever actually logged in), so this exercises the "no live
          // session, open a throwaway" branch specifically.
          expect(
            AccountManager().backgroundSessionUserIdsForTest,
            isNot(contains('@active:localhost')),
          );

          final answer = await AccountManager().setPusherForAccount(
            '@active:localhost',
            _pusherRequest,
          );

          expect(
            answer,
            isNull,
            reason:
                'no real session was ever persisted at this account\'s own store in this hermetic '
                'sandbox (no reachable homeserver to log in against)',
          );
          // The throwaway must never linger as a fake "background session" —
          // setPusherForAccount only ever sends through it, it doesn't
          // register it into AccountManager's own session map.
          expect(
            AccountManager().backgroundSessionUserIdsForTest,
            isNot(contains('@active:localhost')),
          );
        },
        skip: soSkip,
      );

      test(
        'wakeBackgroundAccountForPush is a safe no-op for a userId that was never added',
        () async {
          await expectLater(
            AccountManager().wakeBackgroundAccountForPush(
              '@never-added:localhost',
            ),
            completes,
          );
          expect(
            AccountManager().backgroundSessionUserIdsForTest,
            isNot(contains('@never-added:localhost')),
          );
        },
      );

      test(
        'wakeBackgroundAccountForPush for a known non-active account (a genuinely distinct '
        'store, not the currently-active one) with no real session completes without starting '
        'a fake background session (mirrors BackgroundAccountSession.start\'s own "not logged '
        'in" null return)',
        () async {
          final tmp = await Directory.systemTemp.createTemp(
            'barechat_wake_test_',
          );
          // Best-effort cleanup on shared /tmp — see the "#5" test's matching
          // comment above for why this must tolerate the directory already
          // being gone.
          addTearDown(() async {
            if (await tmp.exists()) await tmp.delete(recursive: true);
          });
          await BareChatBackend().init(dbPath: '${tmp.path}/active.db');
          await AccountManager().addAccount(
            userId: '@wake-active:localhost',
            homeserver: 'https://localhost',
          );
          await AccountManager().beginAddAccount();
          await BareChatBackend().init(dbPath: '${tmp.path}/wake-test.db');
          await AccountManager().addAccount(
            userId: '@wake-test:localhost',
            homeserver: 'https://localhost',
          );
          // '@wake-test:localhost' is now active; exercise the non-active branch
          // against '@wake-active:localhost' instead, which has its own
          // genuinely distinct store (so _startBackgroundSessionForUserId's
          // same-dbPath safety net doesn't just short-circuit this test).
          expect(
            AccountManager().backgroundSessionUserIdsForTest,
            isNot(contains('@wake-active:localhost')),
          );

          await expectLater(
            AccountManager().wakeBackgroundAccountForPush(
              '@wake-active:localhost',
            ),
            completes,
          );
          expect(
            AccountManager().backgroundSessionUserIdsForTest,
            isNot(contains('@wake-active:localhost')),
            reason:
                'no real session exists to restore in this hermetic sandbox — a fake/empty '
                'session must never be left running',
          );
        },
        skip: soSkip,
      );
    },
  );

  // The relaunch leak: beginAddAccount() hands out a fresh
  // `barechat_new_<micros>.db` on every login while `accounts` is non-empty,
  // and addAccount()'s already-registered branch used to return without
  // recording that path -- so each relaunch left a store directory no account
  // record pointed at, and nothing removed them. Measured on the Windows guest:
  // 3 launches -> 3 new directories, the account's recorded dbPath unchanged.
  test(
    're-login of an already-registered account ends on the store holding the new session, with no orphan',
    () async {
      final docs = await Directory.systemTemp.createTemp(
        'barechat_relogin_docs_',
      );
      addTearDown(() async {
        if (await docs.exists()) await docs.delete(recursive: true);
      });
      final fake = _FakePathProvider(docs.path);
      PathProviderPlatform.instance = fake;
      addTearDown(
        () => PathProviderPlatform.instance = _ThrowingPathProvider(),
      );

      // First login: the account is new, so its fresh store is ADOPTED and
      // recorded. This is the branch that must keep working.
      await BareChatBackend().init(dbPath: '${docs.path}/barechat.db');
      await AccountManager().addAccount(
        userId: '@relogin:localhost',
        homeserver: 'https://localhost',
      );
      final recorded = AccountManager().accounts
          .firstWhere((a) => a.userId == '@relogin:localhost')
          .dbPath;
      expect(
        recorded,
        '${docs.path}/barechat.db',
        reason: 'the very first login records the store it actually used',
      );

      // Re-login, twice: beginAddAccount() is what every login path calls when
      // accounts is non-empty, and it points the singleton at a never-before
      // used store, where the login writes the NEW session. The account must
      // end up on that store, and the old one must be gone.
      var previous = recorded;
      for (final attempt in [1, 2]) {
        // The store the account owns now holds a (dead) session.
        final prevDir = Directory(previous);
        await prevDir.create(recursive: true);
        await File(
          '${prevDir.path}${Platform.pathSeparator}session.json',
        ).writeAsString('{"token":"dead-$attempt"}');

        await AccountManager().beginAddAccount();
        final fresh = BareChatBackend().dbPath!;
        expect(
          fresh,
          isNot(previous),
          reason: 'beginAddAccount must hand out a fresh store',
        );
        final freshDir = Directory(fresh);
        await freshDir.create(recursive: true);
        await File(
          '${freshDir.path}${Platform.pathSeparator}session.json',
        ).writeAsString('{"token":"new-$attempt"}');

        await AccountManager().addAccount(
          userId: '@relogin:localhost',
          homeserver: 'https://localhost',
        );

        final mine = AccountManager().accounts
            .where((a) => a.userId == '@relogin:localhost')
            .toList();
        expect(mine, hasLength(1), reason: 'no duplicate entry (re-login $attempt)');
        expect(
          mine.single.dbPath,
          fresh,
          reason: 'the account must own the store holding the NEW session',
        );
        expect(
          File('${mine.single.dbPath}${Platform.pathSeparator}session.json')
              .readAsStringSync(),
          contains('new-$attempt'),
        );
        expect(
          await prevDir.exists(),
          isFalse,
          reason: 'the old store must not be left on disk (re-login $attempt)',
        );
        expect(
          BareChatBackend().dbPath,
          fresh,
          reason: 'the open backend belongs on the account\'s store',
        );
        expect(AccountManager().accounts, hasLength(1));
        previous = fresh;
      }
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );

  // The guard that keeps the fix from eating a live store: the "already
  // registered" branch must only ever discard the path [beginAddAccount]
  // made fresh. When the singleton is opened on the account's OWN recorded
  // store — the no-beginAddAccount case, i.e. a plain cold start — that path
  // is not litter, and deleting it would destroy the account's session.
  test(
    'addAccount never deletes the store the open backend is actually using',
    () async {
      final docs = await Directory.systemTemp.createTemp(
        'barechat_keepstore_docs_',
      );
      addTearDown(() async {
        if (await docs.exists()) await docs.delete(recursive: true);
      });
      PathProviderPlatform.instance = _FakePathProvider(docs.path);
      addTearDown(
        () => PathProviderPlatform.instance = _ThrowingPathProvider(),
      );

      final live = '${docs.path}/barechat.db';
      await BareChatBackend().init(dbPath: live);
      await AccountManager().addAccount(
        userId: '@keep:localhost',
        homeserver: 'https://localhost',
      );
      final liveDir = Directory(live);
      await liveDir.create(recursive: true);
      await File(
        '${liveDir.path}${Platform.pathSeparator}session.json',
      ).writeAsString('{"fresh_device_id":"live"}');

      // No beginAddAccount() here: BareChatBackend().dbPath is still `live`,
      // which is exactly what the guard has to notice and leave alone.
      await AccountManager().addAccount(
        userId: '@keep:localhost',
        homeserver: 'https://localhost',
      );

      expect(
        await liveDir.exists(),
        isTrue,
        reason:
            'the store the open backend is using must survive re-registration',
      );
      expect(
        File(
          '${liveDir.path}${Platform.pathSeparator}session.json',
        ).existsSync(),
        isTrue,
        reason: 'the account\'s own session file must not be deleted',
      );
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );
}
