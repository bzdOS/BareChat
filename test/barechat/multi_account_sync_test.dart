// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-AUTH-004/REQ-PUSH-008 live verification: with a second account added,
// does the first one actually keep syncing (and building notifications) in
// the background instead of going dark the moment a different account
// becomes "active"? A hermetic/mocked test can't prove this — it needs two
// real, concurrently-open matrix-rust-sdk client handles against a real
// homeserver (native/barechat_core/src/lib.rs's `barechat_init` returns a
// distinct handle per call; the question this test actually answers is
// whether running two of them at once, for real, over real network I/O, is
// safe and does what account_manager.dart/background_account_session.dart
// now claim). Deliberately NOT part of this project's fast hermetic
// `flutter test` suite otherwise — this project's established home for
// live-server E2E is tool/e2e_server_check.dart; this test follows that same
// file's env var conventions (E2E_HS) and skips itself entirely (not a
// failure) when the real .so isn't built or no live Synapse is reachable,
// exactly like account_manager_test.dart's own `soAvailable` gate.
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'notification_l10n_en.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.docsPath);
  final String docsPath;

  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;
}

final String _hs = Platform.environment['E2E_HS'] ?? 'http://localhost:8008';

/// Registers a fresh test account directly over HTTP (mirrors
/// tool/e2e_server_check.dart's `_registerFreshAccount` — this homeserver
/// requires `m.login.dummy` UIA for registration). Retries a couple of
/// times on a timeout: tool/e2e_server_check.dart's own `_awaitJobRetrying`
/// documents this exact test Synapse occasionally leaving a single HTTP
/// request stuck with no response at all (suspected Docker port-forwarding
/// flakiness, not a logic bug) — a fresh request on a fresh connection
/// reliably succeeds, so this mirrors that same resilience rather than
/// letting one stuck connection fail an otherwise-passing run.
Future<bool> _registerFreshAccount(String username, String password) async {
  for (var attempt = 0; attempt < 3; attempt++) {
    try {
      final first = await http
          .post(
            Uri.parse('$_hs/_matrix/client/v3/register'),
            headers: {'content-type': 'application/json'},
            body: jsonEncode({
              'username': username,
              'password': password,
              'auth': {'type': 'm.login.dummy'},
            }),
          )
          .timeout(const Duration(seconds: 30));
      if (first.statusCode == 200) return true;
      if (first.statusCode == 401) {
        String? session;
        try {
          session = (jsonDecode(first.body) as Map)['session'] as String?;
        } catch (_) {
          session = null;
        }
        if (session != null) {
          final second = await http
              .post(
                Uri.parse('$_hs/_matrix/client/v3/register'),
                headers: {'content-type': 'application/json'},
                body: jsonEncode({
                  'username': username,
                  'password': password,
                  'auth': {'type': 'm.login.dummy', 'session': session},
                }),
              )
              .timeout(const Duration(seconds: 30));
          if (second.statusCode == 200) return true;
        }
      }
    } catch (_) {
      // retry
    }
  }
  return false;
}

Future<bool> _serverReachable() async {
  try {
    final resp = await http
        .get(Uri.parse('$_hs/_matrix/client/versions'))
        .timeout(const Duration(seconds: 15));
    return resp.statusCode == 200;
  } catch (_) {
    return false;
  }
}

/// Polls [check] every 500ms until it returns true or [timeout] elapses.
/// Returns whether it ever became true.
Future<bool> _waitUntil(
  bool Function() check, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (check()) return true;
    await Future.delayed(const Duration(milliseconds: 500));
  }
  return check();
}

/// Same as [_waitUntil] but for an async check — needed for
/// `BareChatBackend().getRoom`, which is itself a round trip into the Rust
/// FFI layer (job-polled, not a synchronous local read).
Future<bool> _waitUntilAsync(
  Future<bool> Function() check, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (await check()) return true;
    await Future.delayed(const Duration(milliseconds: 500));
  }
  return check();
}

/// Sends [text] into [roomId], retrying on the specific "wrong room state:
/// expected: Joined, got: Invited" exception matrix-sdk's own `room.send()`
/// throws — observed live (reproduced 1 run in ~6): even after
/// `getRoom(...)?.membership` itself already reports `join` (this test's own
/// join-wait above already confirmed that), matrix-sdk's `Room::send()`
/// can still momentarily see the pre-join `Invited` state for the same room
/// handle, a few milliseconds before its own concurrently-running background
/// sync task (`startSync()`, started above) finishes committing the joined
/// state matrix-sdk-wide. Not the same failure mode this test's join-wait
/// already covers (that one guards the FFI membership snapshot; this one
/// guards `room.send()`'s own, separately-timed, internal check) — so this
/// is a second, narrower retry around a proven transient race, not a
/// duplicate of the wait above.
Future<String?> _sendTextMessageRetrying(
  String roomId,
  String text, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (true) {
    try {
      return await BareChatBackend().sendTextMessage(roomId, text);
    } catch (e) {
      if (!e.toString().contains('wrong room state') ||
          DateTime.now().isAfter(deadline))
        rethrow;
      await Future.delayed(const Duration(milliseconds: 500));
    }
  }
}

void main() {
  setUpAll(loadEnL10n);
  TestWidgetsFlutterBinding.ensureInitialized();
  // TestWidgetsFlutterBinding installs a mock HttpOverrides (returns a bare
  // 400 for anything it doesn't recognize, to keep widget tests from making
  // accidental real network calls e.g. for NetworkImage) — this test's own
  // plain HTTP calls (registration + the reachability probe below) are
  // deliberately real, so restore the platform's real HttpClient for them.
  // Note this has no effect on the actual Matrix traffic this test drives
  // through BareChatBackend — that goes over native Rust/reqwest (a
  // completely separate networking stack from Dart's dart:io HttpClient),
  // which is why the rest of this project's test suite already sees real
  // matrix-rust-sdk network activity without needing this override.
  HttpOverrides.global = null;

  const soPath = 'native/barechat_core/target/debug/libbarechat_core.so';
  final soAvailable = File(soPath).existsSync();

  late Directory tmpDocs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AccountManager.resetDocsDirCacheForTest();
    tmpDocs = await Directory.systemTemp.createTemp(
      'barechat_multi_acct_test_',
    );
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
  });

  tearDown(() async {
    AccountManager().disposeBackgroundSessionsForTest();
    try {
      await tmpDocs.delete(recursive: true);
    } catch (_) {
      // best-effort cleanup
    }
  });

  test(
    'account A keeps syncing (and building a notification) in the background '
    'while account B is active — REQ-AUTH-004/REQ-PUSH-008',
    () async {
      if (!await _serverReachable()) {
        if (Platform.environment['BC_WIRE_REQUIRED'] == '1') {
          fail('no homeserver at $_hs, and this run requires one');
        }
        markTestSkipped(
          'SKIP: no live Synapse reachable at $_hs — run integration_test/synapse '
          'or set E2E_HS to point at one',
        );
        return;
      }
      final stamp = DateTime.now().microsecondsSinceEpoch;
      final userA = 'e2e_multi_a_$stamp';
      final userB = 'e2e_multi_b_$stamp';
      const pass = 'MultiAccountTest123!';

      expect(
        await _registerFreshAccount(userA, pass),
        isTrue,
        reason: 'account A registers',
      );
      expect(
        await _registerFreshAccount(userB, pass),
        isTrue,
        reason: 'account B registers',
      );

      // ── First-ever login: account A takes the primary/singleton slot,
      // exactly like a fresh install's first login (main.dart's own
      // startup dbPath). ──
      await BareChatBackend().init(dbPath: '${tmpDocs.path}/a.db');
      await BareChatBackend().login(_hs, userA, pass);
      final fullA = BareChatBackend().userId;
      expect(fullA, isNotNull);
      await AccountManager().addAccount(userId: fullA!, homeserver: _hs);
      await BareChatBackend().startSync();

      final roomId = await BareChatBackend().createRoom(
        name: 'Multi-account sync test room',
      );
      expect(roomId, isNotNull, reason: 'account A creates a room');
      // The room is usable once a sync has brought it into the store.
      expect(
        await _waitUntilAsync(
          () async => await BareChatBackend().getRoom(roomId!) != null,
        ),
        isTrue,
        reason: 'the new room reaches account A',
      );
      final fullB = '@$userB:${fullA!.split(':').last}';
      await BareChatBackend().inviteUser(roomId!, fullB);

      // ── "Add another account" flow (login.dart's real production path):
      // beginAddAccount re-points the singleton at a fresh store BEFORE B
      // logs in, so A's own on-disk session is never touched. ──
      await AccountManager().beginAddAccount();
      await BareChatBackend().login(_hs, userB, pass);
      expect(BareChatBackend().userId, fullB);
      await BareChatBackend().startSync();
      await BareChatBackend().joinRoom(roomId);
      // `joinRoom` only sends the join API call — matrix-sdk's local `Room`
      // object (the thing `sendTextMessage` checks) doesn't flip from
      // Invited to Joined until B's own background sync loop (started
      // above) actually processes a sync response carrying the resulting
      // membership event. Without this wait, sendTextMessage below can race
      // that sync and fail with "wrong room state: expected: Joined, got:
      // Invited" even though the join genuinely succeeded server-side.
      final joined = await _waitUntilAsync(() async {
        final room = await BareChatBackend().getRoom(roomId);
        return room?.membership == BCMembership.join;
      }, timeout: const Duration(seconds: 30));
      expect(
        joined,
        isTrue,
        reason:
            'account B\'s local room state must reach Joined before it can send',
      );
      await AccountManager().addAccount(userId: fullB, homeserver: _hs);

      // The handoff (starting A's background session) is fire-and-forget
      // from addAccount's perspective (an instant "switch" UX, matching
      // switchTo's own design) — poll for it rather than asserting
      // immediately.
      final handedOff = await _waitUntil(
        () => AccountManager().backgroundSessionUserIdsForTest.contains(fullA),
        timeout: const Duration(seconds: 30),
      );
      expect(
        handedOff,
        isTrue,
        reason:
            'account A must be handed off to a live background session once B becomes active',
      );

      // ── B (now the active/foreground account) sends a message into the
      // shared room. ──
      final sent = await _sendTextMessageRetrying(
        roomId,
        'hello from B (background sync test)',
      );
      expect(sent, isNotNull, reason: 'account B sends a message');

      // ── Account A's OWN independent background SyncUseCase — never
      // touching BareChatBackend() (which is B) — must pick it up and
      // build a real notification for it. This is the actual mechanism
      // REQ-PUSH-008 depends on: messagingStyleFor returns non-null
      // exactly when a room has an accumulated, not-yet-shown message
      // (see sync_usecase.dart's own doc comments).
      final sawNotification = await _waitUntil(() {
        final session = AccountManager().backgroundSessionForTest(fullA);
        if (session == null) return false;
        final style = session.sync.messagingStyleFor(
          roomId,
          conversationTitle: 'test',
          isGroup: true,
          l10n: enL10n,
        );
        return style != null;
      }, timeout: const Duration(seconds: 60));
      expect(
        sawNotification,
        isTrue,
        reason:
            "account A's independent background sync loop never saw B's message — "
            'REQ-PUSH-008\'s "notifications for all signed-in accounts" is not actually met',
      );

      // Sanity: the room content itself is really there, not just an
      // incidentally-non-null style from stale state.
      final session = AccountManager().backgroundSessionForTest(fullA);
      final roomsSeenByA = session!.sync.rooms.where((r) => r.id == roomId);
      expect(
        roomsSeenByA,
        isNotEmpty,
        reason: "account A's own sync must actually know about the room",
      );

      // ── REQ-AUTH-004/REQ-PUSH-008 (killed-process multi-account push):
      // setPusherForAccount must reuse A's own already-live
      // BackgroundAccountSession's backend when sending a pusher request for
      // a background account — never opening a second, competing client
      // handle onto the same on-disk store (BackgroundAccountSession's own
      // safety invariant) — and wakeBackgroundAccountForPush must recognize
      // A already has a session running rather than spinning up a duplicate
      // one. A hermetic test can't prove the real-store safety: it needs a
      // real logged-in session (RustSdkBackend.isLoggedIn) to have something
      // real to reuse. ──
      final sessionsBeforePush =
          AccountManager().backgroundSessionUserIdsForTest.length;
      final pushResult = await AccountManager().setPusherForAccount(
        fullA,
        <String, dynamic>{'kind': null, 'app_id': 'im.fluffychat.test'},
      );
      // A live, logged-in background session must be reused (no new session)
      // and the request must be dispatched via its backend (non-null result
      // from the real homeserver, or at worst a server-side rejection — but
      // never a null caused by opening/using a wrong handle).
      expect(
        AccountManager().backgroundSessionUserIdsForTest.length,
        sessionsBeforePush,
        reason:
            "must reuse A's own live BackgroundAccountSession backend, not open a second "
            'competing handle onto the same on-disk store',
      );
      expect(
        pushResult,
        isNotNull,
        reason:
            'a live, logged-in background account must dispatch the pusher request via its own backend',
      );
      final unknownResult = await AccountManager().setPusherForAccount(
        '@no-such-user:localhost',
        <String, dynamic>{'kind': null},
      );
      expect(
        unknownResult,
        isNull,
        reason: 'an unknown userId must not resolve to any account backend',
      );

      final sessionsBeforeWake =
          AccountManager().backgroundSessionUserIdsForTest.length;
      await AccountManager().wakeBackgroundAccountForPush(fullA);
      expect(
        AccountManager().backgroundSessionUserIdsForTest.length,
        sessionsBeforeWake,
        reason:
            'waking an account that already has a live background session running must not spin up '
            'a duplicate one',
      );

      // ── Switching back to A promotes it from background to foreground,
      // and B is now the one handed off instead. ──
      final indexOfA = AccountManager().accounts.indexWhere(
        (a) => a.userId == fullA,
      );
      await AccountManager().switchTo(indexOfA);
      expect(
        BareChatBackend().userId,
        fullA,
        reason: 'switching back must restore A as the active account',
      );
      expect(
        AccountManager().backgroundSessionUserIdsForTest,
        isNot(contains(fullA)),
        reason:
            'A must no longer have a separate background session once promoted back to active',
      );
      final bHandedOff = await _waitUntil(
        () => AccountManager().backgroundSessionUserIdsForTest.contains(fullB),
      );
      expect(
        bHandedOff,
        isTrue,
        reason: 'B must now be the one handed off to background sync',
      );
    },
    skip: soAvailable
        ? false
        : 'SKIP: $soPath not built — run native/build.sh first',
    timeout: const Timeout(Duration(seconds: 300)),
  );
}
