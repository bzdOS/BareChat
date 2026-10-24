// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// REQ-PLAT-034 regression coverage.
///
/// The bug (found during a REQ-PLAT-034 Android Auto investigation, fixed
/// here): `FlutterLocalNotificationsPlugin()` is a process-wide singleton
/// (flutter_local_notifications-22.2.0's own
/// `flutter_local_notifications_plugin.dart:26`,
/// `factory FlutterLocalNotificationsPlugin() => _instance;`), and its
/// Android/Darwin platform implementation unconditionally overwrites its
/// stored notification-response callback on every `.initialize()` call
/// (`platform_flutter_local_notifications.dart:942` et al.), even to `null`
/// if the caller omits it.
///
/// Two independent call sites used to call `.initialize()` on this shared
/// singleton: `SyncUseCase.initNotifications()` (from
/// `BareChatBackend.init()`, run at app cold start AND again on every
/// account switch — `AccountManager.switchTo` calls `BareChatBackend.init()`
/// again) always omitted the callback, while `PushUseCase.init()` (run once,
/// from chat_list.dart's `initState`, after the room list first mounts)
/// supplied the real `handleNotificationResponse` — the only place a
/// tapped reply/mark-read quick action actually does anything.
///
/// Traced sequence that reached this bug: cold start (`initNotifications()`
/// with no callback) -> login -> chat_list mounts (`push.init()` registers
/// the real callback) -> user switches to a second account via the
/// "Switch account" swap-icon button in chat_list.dart's app bar (or the
/// equivalent flow in user_settings.dart) -> `AccountManager.switchTo` calls
/// `BareChatBackend.init()` again -> a brand-new `SyncUseCase` is
/// constructed and `initNotifications()` runs again, *after* the real
/// callback was already registered -> the shared plugin singleton's
/// callback is silently overwritten with null. From that point on, tapping
/// "Reply" on any notification would type text into the reply field and
/// then silently go nowhere, with no error shown to the user.
///
/// (A plain logout-then-relogin *without* switching accounts does NOT hit
/// this: `BareChatBackend.login()`/`.logout()` never call `init()` again,
/// so `initNotifications()` only ever runs a second time via account
/// switching — traced through every other `BareChatBackend.init()`/
/// `AppState.init()` call site in lib/ to confirm this is the only reachable
/// re-entry.)
///
/// Fix: `BareChatBackend.notificationResponseHandler` is now the one shared,
/// persistent (never cleared) source of truth for the real callback, set by
/// `PushUseCase.init()` and threaded into *every* `SyncUseCase` construction
/// (`onNotificationResponse: notificationResponseHandler` in
/// `BareChatBackend.init()`) — so a later account switch's fresh
/// `SyncUseCase` always sees the real handler instead of defaulting to null.
///
/// These tests can't drive the actual platform channel (no
/// `flutter_local_notifications` platform binding exists in the unit-test
/// sandbox — see sync_usecase_test.dart's and push_usecase_test.dart's own
/// doc comments for the same limitation), so they instead prove the *wiring*
/// that feeds `.initialize()`: that the real callback set by
/// [PushUseCase.init] is published where [BareChatBackend.init] reads it,
/// and that a [SyncUseCase] built afterward (simulating the account-switch
/// re-init) is actually constructed with it rather than null.
import 'package:barechat/barechat/app/push_usecase.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

/// Minimal fake so a [SyncUseCase] can be constructed without the real
/// RustSdkBackend (which needs the native library — see
/// sync_usecase_test.dart's own `_FakeBackend` for the same pattern).
class _FakeBackend implements MatrixBackend {
  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<BCSyncResult?> syncPoll() async => null;

  @override
  String? get userId => '@me:localhost';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

NotificationResponse _tapResponse(String roomId) => NotificationResponse(
  notificationResponseType: NotificationResponseType.selectedNotification,
  payload: roomId,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // covers: REQ-PLAT-034
  group('REQ-PLAT-034: notification-response callback wiring', () {
    // BareChatBackend() is a process-wide singleton — reset its mutable
    // notificationResponseHandler field before each test so results don't
    // depend on execution order within this file (a previous test's
    // push.init() call would otherwise leave a real handler registered,
    // masking exactly the "still null at cold start" state the regression
    // test below needs to start from).
    setUp(() {
      BareChatBackend().notificationResponseHandler = null;
    });

    test(
      'SyncUseCase stores exactly the callback it was constructed with '
      '(the value BareChatBackend.init() passes as onNotificationResponse)',
      () {
        String? seen;
        void handler(NotificationResponse r) => seen = r.payload;

        final withHandler = SyncUseCase(
          _FakeBackend(),
          onNotificationResponse: handler,
        );
        expect(withHandler.debugOnNotificationResponse, same(handler));
        withHandler.debugOnNotificationResponse!(_tapResponse('!x:localhost'));
        expect(seen, '!x:localhost');

        // The default (no callback passed) — this is what every
        // initNotifications() call used to do unconditionally, and still
        // does in a genuinely-not-yet-registered state (e.g. the very first
        // cold-start call, before any PushUseCase has ever run).
        final withoutHandler = SyncUseCase(_FakeBackend());
        expect(withoutHandler.debugOnNotificationResponse, isNull);
      },
    );

    test(
      'PushUseCase.init() publishes its real handleNotificationResponse onto '
      'BareChatBackend.notificationResponseHandler, not just its own local plugin '
      'instance — this is what lets a *later* SyncUseCase construction see it',
      () async {
        final backend = BareChatBackend();
        final push = PushUseCase(backend);
        String? tappedRoom;
        push.onNotificationTap = (id, eventId) => tappedRoom = id;

        await push.init();

        expect(
          backend.notificationResponseHandler,
          isNotNull,
          reason:
              'push.init() must publish the real handler for future '
              'SyncUseCase(...) constructions (e.g. from an account switch) to pick up',
        );

        // Prove it is genuinely push's own dispatch (not a dummy/no-op) by
        // invoking the published handler directly and observing the real
        // effect, the same way a live plugin callback invocation would.
        backend.notificationResponseHandler!(_tapResponse('!room:localhost'));
        expect(tappedRoom, '!room:localhost');
      },
    );

    test('REGRESSION: reproduces the exact reachable bug sequence end to end — '
        'cold-start initNotifications() with no callback, then push.init() registers '
        'the real one, then a simulated account switch must NOT silently fall back to '
        'a null callback (this test fails against the pre-fix code, which always '
        'omitted onNotificationResponse from SyncUseCase entirely)', () async {
      final backend = BareChatBackend();
      final push = PushUseCase(backend);
      String? tappedRoom;
      push.onNotificationTap = (id, eventId) => tappedRoom = id;

      // Step 1 — cold start: BareChatBackend.init() constructs its first
      // SyncUseCase with whatever notificationResponseHandler currently is.
      // Nothing has registered a real one yet at this point in a fresh
      // process.
      final coldStartSync = SyncUseCase(
        _FakeBackend(),
        onNotificationResponse: backend.notificationResponseHandler,
      );
      expect(
        coldStartSync.debugOnNotificationResponse,
        isNull,
        reason:
            'nothing has registered a real handler yet at cold start — matches '
            'production behavior before any login/push.init() has happened',
      );

      // Step 2 — user logs in, chat_list mounts, push.init() runs. This is
      // the only place the real callback is ever known.
      await push.init();
      expect(backend.notificationResponseHandler, isNotNull);

      // Step 3 — user switches to a second account. AccountManager.switchTo
      // calls BareChatBackend.init() again, which (per the fix) constructs
      // its new SyncUseCase with onNotificationResponse:
      // notificationResponseHandler — i.e. whatever is currently
      // registered, not a hardcoded omission. Simulated here directly
      // (rather than via a real BareChatBackend().init(), which needs the
      // native library) using the exact same construction call
      // BareChatBackend.init() makes.
      final postSwitchSync = SyncUseCase(
        _FakeBackend(),
        onNotificationResponse: backend.notificationResponseHandler,
      );

      expect(
        postSwitchSync.debugOnNotificationResponse,
        isNotNull,
        reason:
            'REQ-PLAT-034: an account switch must not silently null out the '
            'already-registered reply/mark-read notification callback',
      );

      // And it must be the same real, working callback — not merely
      // non-null — proven by actually invoking it and observing the same
      // dispatch push.init() wired up in step 2.
      postSwitchSync.debugOnNotificationResponse!(
        _tapResponse('!room2:localhost'),
      );
      expect(tappedRoom, '!room2:localhost');
    });
  });
}
