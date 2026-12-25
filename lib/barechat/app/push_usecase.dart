// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_PUSH_USECASE
/// purpose: Push notification for Matrix.
// END_PUSH_USECASE
import 'package:barechat/barechat/app/unsent_reply.dart';
import 'package:barechat/barechat/app/open_store.dart';
import 'package:barechat/barechat/app/notification_target.dart';
import 'package:barechat/barechat/app/app_dirs.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show DartPluginRegistrant;

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/app/account_store_path.dart';
import 'package:barechat/barechat/app/shown_notifications.dart';
//
// Пуш без Google:
//   UnifiedPush (unifiedpush пакет + ntfy из F-Droid).
//   Не требует Google Play Services.
//
// Пуш из Matrix:
//   matrix-rust-sdk умеет client.pusher() — регистрировать HTTP pusher
//   на Matrix homeserver. Но для доставки на телефон нужен транспорт:
//   FCM (Google), APNS (Apple) или UnifiedPush (без Google).
//
// Для десктопа:
//   Постоянный sync через WebSocket — push не нужен, сообщения приходят в real-time.
//   (Поэтому initialize() ниже никогда не получает linuxOptions — на Linux
//   он просто возвращает false и не трогает платформенный канал; см.
//   completeRegistration(), который из-за этого пропускается на Linux.)
//
// Схема:
//   1. UnifiedPush.initialize() — только регистрирует callback-и, сам по
//      себе НЕ выбирает дистрибьютор и не завершает регистрацию.
//   2. completeRegistration() — довершает её: register() с уже сохранённым
//      дистрибьютором, либо подбирает дистрибьютор (см. ниже) и сохраняет.
//   3. UnifiedPush → получает raw push → будит приложение (onMessage)
//   4. Приложение делает sync (уже есть в SyncUseCase)
//   5. SyncUseCase показывает локальную нотификацию (её собственный _poll)
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/notification_strings.dart';
import 'package:flutter/foundation.dart';
// REQ-PUSH-030: MissingPluginException — one of the two shapes "this
// platform has no implementation of that call" arrives in.
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:unifiedpush/unifiedpush.dart';

/// REQ-PUSH-015: SharedPreferences key of the persisted
/// "the OS notification-permission request has already been made on this
/// install" flag — the gate that keeps a cold start from re-asking
/// (the dialog was measured once per cold start on the Android test device before
/// this gate existed; a cold start is a fresh [PushUseCase] instance, so
/// the answer has to come from here).
const String kPushPermissionAskedKey = 'push_permission_requested';

/// Darwin (iOS/macOS) notification category id for quick actions (Reply /
/// Mark as read, #228/#250/#294). Must match the `categoryIdentifier` used
/// on the room notifications shown by SyncUseCase's poll loop.
const String kMessageNotificationCategoryId = 'bc_message';

/// REQ-PUSH-030: what [PushUseCase.readLaunchDetails] did with the
/// cold-launch-details fetch, so a caller (and a test) can tell the three
/// cases apart without reading debug logs.
enum LaunchDetailsOutcome {
  /// The call returned (with or without a pending notification tap) and its
  /// result was routed through `handleLaunchDetails`.
  handled,

  /// The platform has no implementation of this call (Linux). Expected,
  /// deliberately not logged — it would repeat on every single startup.
  unsupported,

  /// The call failed for some other reason on a platform that does implement
  /// it. Logged: this loses a real cold-launch tap and is not expected.
  failed,
}

class PushUseCase {
  final BareChatBackend _backend;
  final _notifPlugin = FlutterLocalNotificationsPlugin();
  bool _initialized = false;

  /// Set once the UnifiedPush callbacks are wired.
  bool _pushWired = false;

  @visibleForTesting
  bool isAndroid = Platform.isAndroid;

  /// purpose: Whether this Android device has no distributor to talk to.
  /// intent: the connector keeps a database and opens it on the app's main
  ///   thread, which is also the thread the UI runs on, at every call that
  ///   asks for the saved distributor or registers; on a slow disk that
  ///   freezes the app for seconds. Listing distributors only asks the
  ///   package manager, so with none installed nothing else is called.
  Future<bool> _noDistributor() async =>
      isAndroid && (await UnifiedPush.getDistributors()).isEmpty;

  /// REQ-PUSH-015: how many times this instance issued the
  /// notification-permission ask. The persisted [kPushPermissionAskedKey]
  /// is what a cold start reads; this counter is the per-process
  /// observation behind the ask-once gate in [init].
  int _permissionAskCount = 0;

  PushUseCase(this._backend);

  /// purpose: Initialize notifications + register UnifiedPush endpoint.
  /// Call once at startup. Registers UP endpoint for push without Google.
  Future<void> init() async {
    if (_initialized) return;
    // REQ-PLAT-034: register [handleNotificationResponse] as the app's one
    // real notification-response handler on the (singleton) backend
    // *before* this method's own `.initialize()` call below activates it
    // for the current session — so that any *later* re-`.initialize()` of
    // the shared `FlutterLocalNotificationsPlugin` singleton (e.g.
    // `BareChatBackend.init()` called again by `AccountManager.switchTo`
    // when the user switches accounts from the chat list's swap-account
    // button) also passes this same real callback instead of `null`. Doing
    // this unconditionally, even though `_initialized` below means this
    // method's body only ever runs once per process, is exactly the point:
    // it makes every future `SyncUseCase.initNotifications()` call for the
    // rest of the process see the real handler, regardless of call order.
    // See `SyncUseCase.initNotifications()`'s doc comment for the exact
    // reachable bug (a silently-dropped notification reply after switching
    // accounts) this closes.
    _backend.notificationResponseHandler = handleNotificationResponse;
    final initStrings = await loadNotificationInitStrings();
    final notificationCategories = initStrings.categories;
    try {
      await _notifPlugin.initialize(
        settings: InitializationSettings(
          linux: LinuxInitializationSettings(
            defaultActionName: initStrings.openApp,
          ),
          android: const AndroidInitializationSettings('@mipmap/ic_launcher'),
          iOS: quietDarwinInitializationSettings(notificationCategories),
          // #2590: omitting macOS settings makes the plugin's initialize()
          // throw ("macOS settings must be set when targeting macOS
          // platform"), which the try/catch below swallowed silently — no
          // local notification of any kind could ever show on macOS.
          macOS: quietDarwinInitializationSettings(notificationCategories),
        ),
        onDidReceiveNotificationResponse: handleNotificationResponse,
        // REQ-PUSH-027: lets Android/iOS invoke "Reply"/"Mark as read" (and
        // only those — see notificationBackgroundHandler's own doc comment)
        // even after the OS has fully killed this process, via a fresh
        // background isolate/engine the plugin spawns itself. No effect on
        // macOS/Linux/Windows — the plugin's own initialize() (see its
        // installed lib/src/flutter_local_notifications_plugin.dart) never
        // forwards this parameter to those platforms' implementations,
        // matching the README's note that actions there always run on the
        // main isolate instead.
        onDidReceiveBackgroundNotificationResponse:
            notificationBackgroundHandler,
      );
      // #41/#117/#210/#636 (REQ-PUSH-001): onDidReceiveNotificationResponse
      // above only fires for a tap while the plugin's platform channel is
      // already live (app backgrounded, not fully killed). When the OS had
      // killed the app entirely and the user taps the tray notification to
      // *launch* it, that callback is never re-delivered for the launch
      // itself — getNotificationAppLaunchDetails() is the plugin's own
      // documented mechanism for recovering that tap after a cold start.
      //
      // Scoped in its own try/catch (push-guard / REQ-PUSH-030) — see
      // [readLaunchDetails] for both halves of that requirement.
      await readLaunchDetails(_notifPlugin.getNotificationAppLaunchDetails);
      // REQ-PUSH-015: on Android 13+ (API 33+ — every device this app can
      // currently target, since compileSdk/targetSdk are both 36),
      // `POST_NOTIFICATIONS` is a dangerous runtime permission that must be
      // explicitly requested, not merely declared in the manifest
      // (flutter_local_notifications' own AndroidManifest.xml already
      // declares it, so it's present in the merged manifest — but
      // declaring it is not the same as the user having granted it).
      // Confirmed live, on this project's own real Android 16 device: with
      // no code anywhere calling this, `adb shell dumpsys notification`
      // showed `im.barechat ... importance=NONE` and
      // `numEnqueuedByApp=4, numPostedByApp=0` — the app was actually
      // attempting to show notifications (a real incoming message, sent
      // from a second real test account while this app was force-stopped)
      // and every single one was silently swallowed by the OS, with no
      // exception, no log line, and no visible error of any kind. This is
      // a real, previously-undiscovered defect: `requestNotificationsPermission()`
      // was never called anywhere in this codebase (confirmed by grepping
      // lib/ before this fix), so no notification could ever actually reach
      // the user on Android 13+ — not merely in the killed-app case this
      // ID is specifically about, but for every notification the app has
      // ever tried to show on such a device. `resolvePlatformSpecificImplementation`
      // returns null on any non-Android platform, so this is a no-op
      // everywhere else; the plugin's own doc comment confirms
      // `requestNotificationsPermission()` itself is a no-op on pre-13
      // Android too, so this is always safe to call unconditionally.
      // Not awaited: the answer comes from a person, and UnifiedPush setup
      // below must not wait for it.
      unawaited(ensurePermissionAsked());
      unawaited(_requestDarwinPermission());
    } catch (e) {
      debugPrint('PushUseCase: notifications unavailable: $e');
    }
    await _wireUnifiedPush();
    _initialized = true;
  }

  /// purpose: Wire the UnifiedPush callbacks and finish registration; does
  ///   nothing on an Android device without a distributor, so that one
  ///   installed later is picked up by the next call.
  Future<void> _wireUnifiedPush() async {
    if (_pushWired) return;
    // Регистрируем UnifiedPush (не требует Google)
    try {
      if (await _noDistributor()) {
        debugPrint('UnifiedPush: no distributor available on this device');
        onPushUnavailable?.call();
        return;
      }
      _pushWired = true;
      final alreadySaved = await UnifiedPush.initialize(
        // REQ-AUTH-004/REQ-PUSH-008: `instance` (ignored here before this
        // fix) is exactly how a killed-process push identifies WHICH
        // signed-in account it's for — UnifiedPush's own model registers a
        // separate endpoint per caller-chosen "instance" string (see
        // registerAccountInstance's own doc), so this app uses each
        // account's own Matrix user id as its instance. Both callbacks below
        // route on it instead of always assuming the single active account.
        onMessage: (msg, instance) {
          debugPrint('UP message: $msg (instance: $instance)');
          unawaited(routeMessageForInstance(instance));
        },
        onNewEndpoint: (endpoint, instance) {
          debugPrint('UP endpoint: ${endpoint.url} (instance: $instance)');
          unawaited(routeNewEndpointForInstance(endpoint.url, instance));
        },
        onRegistrationFailed: (reason, endpoint) {
          debugPrint('UP registration failed: $reason');
        },
        onUnregistered: (endpoint) {
          debugPrint('UP unregistered');
        },
      );
      // initialize() only wires up the callbacks above and reports whether a
      // distributor is already saved — it never itself selects one or calls
      // register() (confirmed by reading the vendored unifiedpush 6.2.0
      // sources). Desktop/Linux never passes `linuxOptions` above, so
      // UnifiedPushPlatform.instance there has no D-Bus storage set up and
      // any distributor call would throw; push isn't needed on desktop
      // anyway (see file header), so skip completion there.
      if (!Platform.isLinux) {
        await completeRegistration(alreadySaved);
      }
    } catch (e) {
      debugPrint('UnifiedPush not available: $e');
    }
  }

  /// purpose: Issue the OS notification-permission ask once per install
  /// (REQ-PUSH-015) when the persisted install flag
  /// [kPushPermissionAskedKey] has not been set yet: mark the flag made and
  /// issue the ask through the local notifications plugin; an install that
  /// already asked (granted or denied) is left untouched, so a cold start
  /// never re-asks.
  /// Public + [visibleForTesting] so a test can drive the gate on a Linux
  /// test host where the Android platform-specific implementation is not
  /// reachable.
  @visibleForTesting
  Future<void> ensurePermissionAsked() async {
    if (await permissionAsked()) return;
    _permissionAskCount += 1;
    await markPermissionAsked();
    try {
      await _notifPlugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.requestNotificationsPermission();
    } catch (e) {
      debugPrint('PushUseCase: notifications unavailable: $e');
    }
  }

  // START_REQUEST_DARWIN_PERMISSION
  // purpose: ask macOS/iOS for notification permission once the user is in.
  // intent: not behind the install flag: the OS shows its prompt only while the answer is still unknown, so a prompt the user quit on comes back.
  // input: none.
  // output: completes when the person answers; callers do not await it.
  // sideEffects: OS permission prompt.
  Future<void> _requestDarwinPermission() async {
    try {
      await _notifPlugin
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >()
          ?.requestPermissions(alert: true, badge: true, sound: true);
      await _notifPlugin
          .resolvePlatformSpecificImplementation<
            MacOSFlutterLocalNotificationsPlugin
          >()
          ?.requestPermissions(alert: true, badge: true, sound: true);
    } catch (e) {
      debugPrint('PushUseCase: notifications unavailable: $e');
    }
  }
  // END_REQUEST_DARWIN_PERMISSION

  /// purpose: Whether the OS notification-permission request has already
  /// been made on this install (REQ-PUSH-015). Read through
  /// [SharedPreferences] so a cold start — a fresh [PushUseCase] instance,
  /// the state the permission dialog was measured in — sees the
  /// install-wide flag instead of re-asking.
  /// Public + [visibleForTesting] so a test can drive the cold-start gate
  /// from a known flag state (on this Linux test host the Android
  /// platform-specific implementation is not reachable, so the persisted
  /// flag is the only observable of the ask).
  @visibleForTesting
  Future<bool> permissionAsked() async =>
      (await SharedPreferences.getInstance()).getBool(
        kPushPermissionAskedKey,
      ) ??
      false;

  /// purpose: Mark the OS notification-permission request as made on this
  /// install (REQ-PUSH-015) — granted or denied; a denial is
  /// remembered the same way, the user keeps a path to re-enable the
  /// permission from the app settings.
  /// Public + [visibleForTesting] so a test can drive the cold-start gate
  /// (the ask itself is issued by [init] via the local notifications plugin,
  /// which the Linux test host cannot run).
  @visibleForTesting
  Future<void> markPermissionAsked() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(kPushPermissionAskedKey, true);
  }

  /// purpose: How many times this instance issued the notification-permission
  /// ask (REQ-PUSH-015). The persisted [kPushPermissionAskedKey]
  /// is what a cold start reads; this counter is the per-process observation
  /// behind the ask-once gate in [init].
  /// Public + [visibleForTesting] so a test can assert the gate really
  /// skipped an install that had already asked.
  @visibleForTesting
  int get permissionAskCount => _permissionAskCount;

  /// purpose: Finish UnifiedPush registration so push actually gets
  /// delivered. The package's own doc-comment on [UnifiedPush.register] says
  /// it "needs to be called at every app startup with the same distributor
  /// and token" — [init] above only wired up callback handlers, it never
  /// called [UnifiedPush.register], so no push endpoint was ever obtained
  /// and [onNewEndpoint] (which registers the Matrix pusher) could never
  /// fire.
  ///
  /// Order, per the package README's own recommended flow: reuse the saved
  /// distributor if there is one ([alreadySaved]); else try the system's
  /// current/default distributor (no UI needed); else fall back to the
  /// first distributor UnifiedPush reports — BareChat ships no
  /// distributor-picker dialog (unlike the optional `unifiedpush_ui`
  /// package), so a bare default choice is used instead of prompting.
  ///
  /// Public + [visibleForTesting] so a test can drive it directly against a
  /// fake [UnifiedPushPlatform] without a real distributor app installed.
  @visibleForTesting
  Future<void> completeRegistration(bool alreadySaved) async {
    var canRegister = alreadySaved;
    if (!canRegister) {
      canRegister = await UnifiedPush.tryUseCurrentOrDefaultDistributor();
    }
    if (!canRegister) {
      final distributors = await UnifiedPush.getDistributors();
      if (distributors.isEmpty) {
        debugPrint('UnifiedPush: no distributor available on this device');
        onPushUnavailable?.call();
        return;
      }
      await UnifiedPush.saveDistributor(distributors.first);
      canRegister = true;
    }
    if (canRegister) await UnifiedPush.register();
  }

  /// purpose: List installed UnifiedPush distributors (e.g. ntfy, Gotify) for
  /// a settings picker (#2250/#2268/#2851/#3212/#3231). Android/Linux only —
  /// callers should gate on Platform before showing a picker UI.
  Future<List<String>> availableDistributors() => UnifiedPush.getDistributors();

  /// purpose: The distributor currently saved for push, if any.
  Future<String?> currentDistributor() async =>
      await _noDistributor() ? null : await UnifiedPush.getDistributor();

  /// purpose: Explicitly pick a distributor and (re-)register with it. Once
  /// saved, the next app start's [completeRegistration] sees it as
  /// `alreadySaved` and reuses it directly instead of auto-picking, so the
  /// app never silently switches the user's chosen provider.
  Future<void> chooseDistributor(String distributor) async {
    await UnifiedPush.saveDistributor(distributor);
    // installed after the start: the callbacks are not wired yet
    if (isAndroid) await _wireUnifiedPush();
    await UnifiedPush.register();
  }

  /// purpose: A raw UnifiedPush message doesn't carry enough room/event info
  /// to build a notification directly (the payload is often just an opaque
  /// encrypted counter). Instead, wake the existing Rust-side sync loop so
  /// SyncUseCase's own poll — which already shows local notifications, see
  /// sync_usecase.dart's `_poll` — picks up the new event(s) and notifies,
  /// exactly as it would if the app were already running (REQ-PUSH-005/006/015).
  /// Public + [visibleForTesting] (not just the `onMessage` closure's private
  /// helper) so the "never crash when there's no active session" guard is
  /// itself covered by a real test, not only readable from source — the
  /// UnifiedPush plugin's own `initialize()` never even reaches this app's
  /// callback on this Linux test host (it short-circuits when no
  /// `linuxOptions` was passed, before touching the platform channel at
  /// all — see `init()`'s call above), so there is no way to drive this
  /// through the full plugin round trip in this sandbox.
  @visibleForTesting
  void wakeSyncForPush() {
    if (!_backend.isInitialized) return;
    unawaited(
      _backend.startSync().catchError((e) {
        debugPrint('PushUseCase: sync wake failed: $e');
      }),
    );
  }

  /// purpose: Register an HTTP push endpoint with the Matrix homeserver
  ///   through the core (REQ-PUSH-015). The core owns the Matrix shape of the
  ///   request: it derives the push-gateway URL from the raw endpoint, fills
  ///   `device_display_name` and `lang`, and an access token that expired
  ///   while the process was killed is refreshed and the request retried on
  ///   the core's own request path (the machinery /sync already uses) instead
  ///   of the old Dart-side HTTP POST that had none of it.
  /// Public + [visibleForTesting] (not just the `onNewEndpoint` closure's
  /// private helper) so this wiring itself is covered by a real test, the
  /// same way [completeRegistration]/[wakeSyncForPush] already are.
  @visibleForTesting
  Future<void> registerMatrixPusher(String endpoint) async {
    debugPrint('Matrix pusher registration for: $endpoint');
    try {
      final answer = await setPusherOf(
        _backend.backend,
        httpPusherRequest(endpoint: endpoint),
      );
      if (answer['error'] != null) {
        debugPrint(
          'Pusher registration failed: ${answer['error']} (${answer['status']})',
        );
        return;
      }
      debugPrint('Pusher registered: $endpoint');
    } catch (e) {
      debugPrint('Pusher registration failed: $e');
    }
  }

  // ───────────────────── REQ-AUTH-004 / REQ-PUSH-008 ─────────────────────
  // Multi-account push routing: the live-in-process case (app running,
  // foregrounded or backgrounded but not killed) already works correctly —
  // each non-active account has its own BackgroundAccountSession with an
  // independent sync loop, entirely unrelated to UnifiedPush. What UnifiedPush
  // is actually for is the OS-killed-app case: without a per-account
  // registration, only the single active account's endpoint ever exists at
  // all, so a message arriving for any OTHER signed-in account has no
  // Matrix pusher pointing anywhere and the OS is simply never asked to wake
  // this app for it. Everything below fixes that by giving each account its
  // own UnifiedPush "instance" (named after its own Matrix user id) and
  // routing both `onNewEndpoint`/`onMessage` on it, instead of always
  // assuming whichever account happens to be active.

  /// True when [instance] identifies the CURRENTLY active/foreground account
  /// (or is the original single-account "default" instance
  /// [completeRegistration] always registers) — the one case this class
  /// already handled correctly before multi-account push existed. Every
  /// OTHER instance names a specific background account by its own Matrix
  /// user id (see [registerAccountInstance]).
  ///
  /// Checks [BareChatBackend.isInitialized] before ever touching `.userId` —
  /// same reason [wakeSyncForPush] checks it first: `BareChatBackend`'s
  /// `.userId` (like `.isLoggedIn`/`.homeserver`) delegates to an internal
  /// `late final` field only assigned inside `.init()`, so reading it before
  /// any session was ever restored throws `LateInitializationError` rather
  /// than returning null.
  bool _isActiveInstance(String instance) {
    if (instance.isEmpty || instance == 'default') return true;
    return _backend.isInitialized && instance == _backend.userId;
  }

  /// purpose: Register a UnifiedPush "instance" for one signed-in account,
  /// named after its own Matrix user id. Without this, only the single
  /// anonymous "default" instance [completeRegistration] registers for
  /// whichever account happens to be active ever gets a real endpoint —
  /// every OTHER signed-in account's homeserver never even attempts to push
  /// for it, so the OS never wakes this app for it once the process is
  /// fully killed. UnifiedPush's own model (see the vendored unifiedpush
  /// 6.2.0 package's `register`/`instance` doc comments) is built for
  /// exactly this: several independently-addressable endpoints from the same
  /// distributor, each named by a caller-chosen instance string.
  ///
  /// Calls [init] first (idempotent) so the plugin's callback dispatcher is
  /// always wired before this registers — the unifiedpush_android
  /// connector's own doc comment on `initializeCallback` warns the
  /// corresponding `onNewEndpoint` is silently lost if `register` runs
  /// first. A no-op on Linux/desktop (no distributor storage is ever set up
  /// there — see [init]'s own Platform.isLinux guard) and best-effort like
  /// [completeRegistration] itself: a failed registration (e.g. offline) is
  /// logged, never thrown — called from AccountManager on every app start
  /// and every new-account login, so one account's failure must never take
  /// down another's.
  Future<void> registerAccountInstance(String userId) async {
    if (userId.isEmpty || Platform.isLinux) return;
    await init();
    if (await _noDistributor()) return;
    if (isAndroid) await _wireUnifiedPush();
    await registerAccountInstanceUnguarded(userId);
  }

  /// purpose: The actual `UnifiedPush.register` call [registerAccountInstance]
  /// makes once past its Linux/empty-userId guard — split out and made
  /// public + [visibleForTesting] so a test can drive it directly against a
  /// fake [UnifiedPushPlatform] on this Linux test host, the same way
  /// [completeRegistration] already bypasses [init]'s own platform guard.
  @visibleForTesting
  Future<void> registerAccountInstanceUnguarded(String userId) async {
    try {
      await UnifiedPush.register(instance: userId);
    } catch (e) {
      debugPrint('PushUseCase: instance registration failed for $userId: $e');
    }
  }

  /// purpose: Undo [registerAccountInstance] when an account is removed
  /// (REQ-AUTH-006's `AccountManager.removeAccount`) — best-effort, so a
  /// stray registration left on the distributor after logout doesn't keep
  /// consuming push slots for an account that no longer exists locally.
  Future<void> unregisterAccountInstance(String userId) async {
    if (userId.isEmpty || Platform.isLinux) return;
    if (await _noDistributor()) return;
    await unregisterAccountInstanceUnguarded(userId);
  }

  /// Same [visibleForTesting] split as [registerAccountInstanceUnguarded],
  /// for the same reason.
  @visibleForTesting
  Future<void> unregisterAccountInstanceUnguarded(String userId) async {
    try {
      await UnifiedPush.unregister(userId);
    } catch (e) {
      debugPrint('PushUseCase: instance unregistration failed for $userId: $e');
    }
  }

  /// purpose: Route a fresh UnifiedPush endpoint to the right account's own
  /// Matrix pusher registration — the active account's [registerMatrixPusher]
  /// when [instance] identifies it (or is the legacy "default" instance), or
  /// [sendPusherForAccount] for any other known account (a background
  /// account — see `BackgroundAccountSession`). Falls back to the active
  /// backend for an unrecognized instance rather than silently dropping the
  /// endpoint. Public + [visibleForTesting] so a test can drive the routing
  /// decision directly, the same way [wakeSyncForPush] already is.
  @visibleForTesting
  Future<void> routeNewEndpointForInstance(
    String endpointUrl,
    String instance,
  ) async {
    if (_isActiveInstance(instance)) {
      await registerMatrixPusher(endpointUrl);
      return;
    }
    final request = httpPusherRequest(endpoint: endpointUrl);
    final send = sendPusherForAccount;
    if (send == null) {
      // No per-account sender wired in this context — fall back to the
      // active backend rather than silently dropping a real endpoint the
      // distributor just handed us.
      await registerMatrixPusher(endpointUrl);
      return;
    }
    debugPrint('Matrix pusher registration for $instance: $endpointUrl');
    try {
      final answer = await send(instance, request);
      if (answer == null) {
        // Unrecognized instance (a stray/removed account): same fallback.
        await registerMatrixPusher(endpointUrl);
        return;
      }
      if (answer['error'] != null) {
        debugPrint(
          'Pusher registration failed for $instance: ${answer['error']}',
        );
        return;
      }
      debugPrint('Pusher registered for $instance: $endpointUrl');
    } catch (e) {
      debugPrint('Pusher registration failed for $instance: $e');
    }
  }

  /// purpose: Route a raw UnifiedPush message to the right account's own
  /// sync-and-notify path — [wakeSyncForPush] for the active account (or the
  /// legacy "default" instance), or [wakeBackgroundAccountForPush] for any
  /// other known (background) account, so a killed-process push naming a
  /// background account by instance actually reaches THAT account's own
  /// `BackgroundAccountSession` instead of only ever being able to wake
  /// whichever account happens to be active. Public + [visibleForTesting]
  /// for the same reason as [routeNewEndpointForInstance].
  @visibleForTesting
  Future<void> routeMessageForInstance(String instance) async {
    if (_isActiveInstance(instance)) {
      wakeSyncForPush();
      return;
    }
    try {
      await wakeBackgroundAccountForPush?.call(instance);
    } catch (e) {
      debugPrint(
        'PushUseCase: background account wake failed for $instance: $e',
      );
    }
  }

  /// Sends one pusher request on behalf of an account OTHER than the active
  /// one (see [routeNewEndpointForInstance]) through that account's own core
  /// handle; null when the account is unknown. Injected — kept out of a
  /// direct AccountManager import so this file's tests can drive the routing
  /// decision with a fake instead of AccountManager's real
  /// SharedPreferences/FFI-backed sessions — and wired to the real
  /// `AccountManager.setPusherForAccount` by `AppState.push`'s getter.
  Future<Map<String, dynamic>?> Function(
    String userId,
    Map<String, dynamic> request,
  )?
  sendPusherForAccount;

  /// Wakes ONE specific non-active account's own sync-and-notify path (see
  /// [routeMessageForInstance]). Injected for the same reason as
  /// [sendPusherForAccount]; wired to
  /// `AccountManager.wakeBackgroundAccountForPush` by `AppState.push`'s
  /// getter.
  Future<void> Function(String userId)? wakeBackgroundAccountForPush;

  /// Called when a notification is tapped — opens the room. [eventId] is
  /// the specific message the notification was about when the payload
  /// carried one (`<roomId>|<eventId>`), so the caller can scroll/highlight
  /// it; null for a room-only payload (REQ-PUSH-001).
  void Function(String roomId, String? eventId)? onNotificationTap;

  /// Called when no UnifiedPush distributor could be found on this device,
  /// so push cannot be delivered at all. UI wires this to a dismissible
  /// "push not available" dialog with a persisted "do not show again"
  /// choice (#2320/#2374).
  void Function()? onPushUnavailable;

  /// purpose: Route a tapped notification or a quick action (Reply / Mark as
  /// read, #228/#250/#294) back to the right handler. Payload format is
  /// [NotificationTarget]'s — see SyncUseCase's `_showRoomNotification`.
  /// Public + [visibleForTesting] so a test can drive it directly, the same
  /// way [completeRegistration] is — the plugin never invokes this callback
  /// in the unit-test sandbox since no platform channel is registered.
  @visibleForTesting
  void handleNotificationResponse(NotificationResponse response) {
    final payload = response.payload;
    if (payload == null || payload.isEmpty) return;
    final target = NotificationTarget.parse(payload);
    if (target == null) return;
    switch (response.actionId) {
      case 'mark_read' || 'reply':
        unawaited(_handleAction(target, response));
      default:
        onNotificationTap?.call(target.roomId, target.eventId);
    }
  }

  /// purpose: A quick action of a notification. With the app lock on nothing is
  /// done from outside the app, also for a notification posted before the lock:
  /// the app is shown behind its lock, a typed reply waits as a draft.
  Future<void> _handleAction(
    NotificationTarget target,
    NotificationResponse response,
  ) async {
    final text = response.input?.trim() ?? '';
    final reply = response.actionId == 'reply';
    if (reply && text.isEmpty) return;
    if (await notificationsLocked()) {
      if (reply) await keepUnsentReply(target, text);
      return _openInstead(target);
    }
    return reply
        ? _handleReplyAction(target, text)
        : _handleMarkReadAction(target);
  }

  /// purpose: If [details] says the app was launched by tapping a
  /// notification (rather than a normal cold start), route it through the
  /// same handler a live tap uses. The plugin never re-fires
  /// [handleNotificationResponse] for a cold launch — this is the only way
  /// a tap that killed-and-relaunched the app is ever detected
  /// (#41/#117/#210/#636, REQ-PUSH-001). Public + [visibleForTesting] so it
  /// can be driven directly with a fake [NotificationAppLaunchDetails] (a
  /// plain constructible data class — no platform channel needed) instead
  /// of requiring an actual cold launch.
  /// REQ-PUSH-030: fetch the cold-launch notification tap (if any) and route
  /// it through [handleLaunchDetails], isolating this ONE plugin call's
  /// failure from the rest of [init].
  ///
  /// Two distinct things this requirement asks for, which is why the catch
  /// discriminates instead of being a bare catch-all:
  ///
  ///  * *Later init steps must still run.* `getNotificationAppLaunchDetails()`
  ///    has no implementation on Linux —
  ///    `flutter_local_notifications_platform_interface`'s base class declares
  ///    it as an [UnimplementedError] for platforms to override, and
  ///    `flutter_local_notifications_linux` never overrides it. Previously
  ///    this call sat unguarded in [init]'s single big try block, so on Linux
  ///    it threw past the Android notification-permission request below it.
  ///
  ///  * *No per-startup log noise.* [init] runs once per app start, so on
  ///    Linux that same throw logged an identical, unactionable line on every
  ///    single launch. An expected-unimplemented outcome is therefore
  ///    deliberately NOT logged.
  ///
  /// What is deliberately still logged: anything else. A genuine failure of
  /// this call on a platform that does implement it (Android/iOS/macOS) costs
  /// the user a cold-launch tap silently landing on the room list instead of
  /// the room they tapped — hiding that behind the same silence as Linux's
  /// known no-op would be a worse bug than the log spam being fixed here.
  /// Only [UnimplementedError] and [MissingPluginException] — the two shapes
  /// "this platform has no implementation" actually arrives in — are treated
  /// as expected.
  ///
  /// [fetch] is a parameter rather than a direct `_notifPlugin` call purely so
  /// this behaviour is testable: the plugin instance itself is not injectable,
  /// and its real `initialize()` cannot run in a widget test at all.
  @visibleForTesting
  Future<LaunchDetailsOutcome> readLaunchDetails(
    Future<NotificationAppLaunchDetails?> Function() fetch,
  ) async {
    try {
      handleLaunchDetails(await fetch());
      return LaunchDetailsOutcome.handled;
    } on UnimplementedError {
      // The platform-interface base class's own default. Expected on Linux,
      // once per startup, forever — see the doc comment on why this one is
      // deliberately silent.
      return LaunchDetailsOutcome.unsupported;
    } on MissingPluginException {
      // The same "no implementation here" fact arriving over the method
      // channel instead of from the Dart base class.
      return LaunchDetailsOutcome.unsupported;
    } catch (e) {
      debugPrint('PushUseCase: getNotificationAppLaunchDetails failed: $e');
      return LaunchDetailsOutcome.failed;
    }
  }

  void handleLaunchDetails(NotificationAppLaunchDetails? details) {
    final response = details?.notificationResponse;
    if (details?.didNotificationLaunchApp == true && response != null) {
      handleNotificationResponse(response);
    }
  }

  /// purpose: "Mark as read" quick action — completes without opening the
  /// app. This only ever runs while this isolate/process is alive (i.e.
  /// this [PushUseCase] and its [_backend] already exist) — see
  /// [notificationBackgroundHandler] below for the separate code path that
  /// handles the same action when the OS has fully killed the process
  /// (REQ-PUSH-027).
  Future<void> _handleMarkReadAction(NotificationTarget target) async {
    final eventId = target.eventId;
    final other = _otherCore(target);
    if (other == null && !_isOpenAccount(target)) return _openInstead(target);
    try {
      if (eventId != null) {
        await (other?.markRead(target.roomId, eventId) ??
            _backend.markRead(target.roomId, eventId));
      }
      cancelRoomNotification(target.roomId);
    } catch (e) {
      debugPrint('PushUseCase: mark-as-read action failed: $e');
    }
  }

  /// purpose: "Reply" quick action — sends the text typed into the
  /// notification's inline input directly, without opening the app. It goes
  /// from the account the notification was shown to and from no other.
  Future<void> _handleReplyAction(
    NotificationTarget target,
    String text,
  ) async {
    final other = _otherCore(target);
    if (other == null && !_isOpenAccount(target)) {
      await keepUnsentReply(target, text);
      return _openInstead(target);
    }
    try {
      if (other != null) {
        await other.sendMessage(
          target.roomId,
          jsonEncode({'body': text, 'msgtype': 'm.text'}),
        );
      } else {
        await _backend.sendTextMessage(target.roomId, text);
      }
      cancelRoomNotification(target.roomId);
    } on MessageQueuedException {
      cancelRoomNotification(target.roomId);
    } catch (e) {
      debugPrint('PushUseCase: reply action failed: $e');
      await keepUnsentReply(target, text);
    }
  }

  /// Whether the open account is the one [target] was shown to. Without a
  /// recorded account that holds only while there is no second one.
  bool _isOpenAccount(NotificationTarget target) => target.account == null
      ? AccountManager().accounts.length <= 1
      : target.account == _backend.userId;

  /// The background core of the account [target] names, when it is not the
  /// open one and is syncing.
  MatrixBackend? _otherCore(NotificationTarget target) {
    final account = target.account;
    if (account == null || account == _backend.userId) return null;
    return AccountManager().backgroundBackend(account);
  }

  /// Nothing is sent: the notification stays and the app is shown.
  void _openInstead(NotificationTarget target) {
    debugPrint('PushUseCase: the account of this notification is not at hand');
    onNotificationTap?.call(target.roomId, target.eventId);
  }

  /// purpose: Show a local notification for a Matrix event.
  Future<void> showNotification({
    required int id,
    required String title,
    required String body,
    String? payload,
  }) async {
    try {
      final l10n = await loadNotificationL10n();
      await noteNotificationShown(id);
      await _notifPlugin.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            'messages',
            l10n.messages,
            importance: Importance.high,
            priority: Priority.high,
          ),
          iOS: const DarwinNotificationDetails(),
        ),
        payload: payload,
      );
    } catch (e) {
      debugPrint('PushUseCase: show failed: $e');
    }
  }

  void cancelRoomNotification(String roomId) {
    unawaited(
      cancelShownNotification(
        roomId.hashCode,
        () => _notifPlugin.cancel(id: roomId.hashCode),
      ),
    );
  }

  void cancelAll() {
    _notifPlugin.cancelAll();
  }
}

// ───────────────────────── REQ-PUSH-027 ─────────────────────────
// Background-isolate handling of "Reply"/"Mark as read" quick actions for
// when the OS has fully killed the app process. Deliberately top-level, not
// on [PushUseCase]: the plugin serializes the callback via
// `PluginUtilities.getCallbackHandle`, which only accepts a top-level or
// static function, never an instance method closure bound to a particular
// [PushUseCase]/[BareChatBackend] — and there is no live instance of either
// to bind to anyway, since the isolate this runs in is a brand-new one the
// plugin spawns itself (a separate Flutter engine on Android; see the
// installed flutter_local_notifications' README "Notification Actions"
// section), with none of the foreground process's state.

/// purpose: The plugin's actual entry point, registered via
/// `onDidReceiveBackgroundNotificationResponse` in [PushUseCase.init].
/// Must carry `@pragma('vm:entry-point')` — confirmed against the
/// installed flutter_local_notifications 22.2.0 README's own documented
/// pattern for this callback — so the AOT compiler never tree-shakes it
/// away; it has no Dart call site of its own, only ever a native one.
@pragma('vm:entry-point')
void notificationBackgroundHandler(NotificationResponse response) {
  // Must be the very first thing this isolate does, before touching ANY
  // other plugin. Confirmed by reading flutter_local_notifications 22.2.0's
  // own installed lib/src/callback_dispatcher.dart: the background isolate
  // it spawns calls only `WidgetsFlutterBinding.ensureInitialized()`, never
  // this — so without it, path_provider (needed below to find the session
  // db) has no working platform channel registered in this isolate at all.
  DartPluginRegistrant.ensureInitialized();
  unawaited(handleBackgroundNotificationResponse(response));
}

/// purpose: The real "Reply"/"Mark as read" logic for a background wake,
/// split out of [notificationBackgroundHandler] purely so a test can call
/// it directly with a fake [backendFactory] — this sandbox has no way to
/// actually kill this process and re-invoke a plugin-spawned background
/// isolate against a real on-disk session, so that end-to-end path is
/// exercised here only down to "a plain Dart function runs the right FFI
/// calls for the right actionId, and cleans up after itself", not further.
///
/// Unlike [PushUseCase._handleMarkReadAction]/[_handleReplyAction] (which
/// reuse the app's single, already-open, already-logged-in
/// [BareChatBackend] singleton because they only ever run in the foreground
/// process where it's guaranteed to already exist — see
/// app_state.dart's `PushUseCase get push => _push ??= PushUseCase(backend)`),
/// this constructs its own throwaway [MatrixBackend] and disposes it again
/// before returning, win or lose: the background isolate that calls this
/// has no access to that foreground singleton at all (separate isolate,
/// separate static state), and must not assume the foreground process is
/// even alive, let alone reuse anything of its.
@visibleForTesting
Future<void> handleBackgroundNotificationResponse(
  NotificationResponse response, {
  Future<MatrixBackend?> Function()? backendFactory,
  void Function(String roomId)? cancelNotification,
}) async {
  final payload = response.payload;
  if (payload == null || payload.isEmpty) return;
  final target = NotificationTarget.parse(payload);
  if (target == null) return;
  final roomId = target.roomId;
  final eventId = target.eventId;

  final actionId = response.actionId;
  // A plain tap (no actionId) has nothing for a background isolate to do —
  // there is no running UI to route to. getNotificationAppLaunchDetails()
  // is what actually recovers that case, on the next real launch (see
  // PushUseCase.init/handleLaunchDetails, REQ-PUSH-001).
  if (actionId != 'mark_read' && actionId != 'reply') return;
  if (await notificationsLocked()) {
    await _keepBackgroundReply(target, response);
    return;
  }

  MatrixBackend? backend;
  try {
    backend = await (backendFactory != null
        ? backendFactory()
        : _defaultBackgroundBackend(target.account));
    // No session file on disk (never logged in, or logged out since), or
    // the FFI init itself failed (e.g. a corrupted db) — no-op rather than
    // crash this background isolate either way.
    if (backend == null) {
      await _keepBackgroundReply(target, response);
      return;
    }

    // Mirrors handleNotificationResponse/_handleMarkReadAction/
    // _handleReplyAction's exact foreground semantics, so the product
    // behavior of a quick action doesn't depend on whether the process
    // happened to be alive when it was tapped: mark_read always dismisses
    // the notification (even with no eventId to act on), while reply only
    // dismisses it when there was real text to actually send.
    switch (actionId) {
      case 'mark_read':
        if (eventId != null && eventId.isNotEmpty) {
          await backend.markRead(roomId, eventId);
        }
        (cancelNotification ?? _cancelBackgroundNotification)(roomId);
      case 'reply':
        final text = response.input?.trim();
        if (text != null && text.isNotEmpty) {
          await backend.sendMessage(
            roomId,
            jsonEncode({'body': text, 'msgtype': 'm.text'}),
          );
          (cancelNotification ?? _cancelBackgroundNotification)(roomId);
        }
    }
  } on MessageQueuedException {
    (cancelNotification ?? _cancelBackgroundNotification)(roomId);
  } catch (e) {
    debugPrint('PushUseCase: background action failed: $e');
    await _keepBackgroundReply(target, response);
  } finally {
    // Always release the native FFI handle opened for this one action, on
    // every exit path including the exceptions caught above — a background
    // isolate that leaks a lock on the SQLCipher db file could block the
    // next normal foreground launch from opening that same db (barechat_
    // destroy's own doc comment in native/barechat_core/src/lib.rs confirms
    // this is a real close, not just a handle drop: it aborts any
    // background tasks and drops the Client — and with it its sqlite/
    // crypto store connections — while its own tokio runtime is still
    // alive to run that teardown).
    backend?.dispose();
  }
}

Future<void> _keepBackgroundReply(
  NotificationTarget target,
  NotificationResponse response,
) async {
  final text = response.input?.trim();
  if (response.actionId == 'reply' && text != null && text.isNotEmpty) {
    await keepUnsentReply(target, text);
  }
}

/// purpose: Open a throwaway [RustSdkBackend] against whichever account is
/// actually active, for exactly one action. Returns null — never throws —
/// for every "nothing safe to do" case: no path_provider platform channel
/// available in this isolate, no session persisted on disk at the resolved
/// path, or the FFI init itself failing.
///
/// REQ-PUSH-027: this used to *always* resolve the single/primary-account
/// db path (`${dir.path}/barechat.db`, matching lib/main.dart's own
/// cold-start default), never consulting [AccountManager]'s own persisted
/// active-account index — so a quick action arriving while a secondary
/// account was the active one acted against the wrong (or no) session in
/// the background. Fixed by delegating to [resolveBackgroundDbPath], which
/// re-derives just enough of `AccountManager.load()`'s own SharedPreferences
/// parsing to answer "which db" without instantiating the full
/// [AccountManager] singleton itself — that class is wired for the
/// foreground app lifecycle (ChangeNotifier, UI screens, live background
/// sync sessions for every other account) and has no place running from a
/// background isolate that may not even have a live Flutter engine behind
/// it. See that function's own doc for exactly which cases still fall back
/// to the primary path.
///
/// Still unresolved by this fix, and out of scope for it: whether the
/// background handler this feeds ([handleBackgroundNotificationResponse])
/// actually fires at all on a real device once the OS has fully killed the
/// process — that's real-device verification, not something this sandbox
/// can prove either way.
Future<MatrixBackend?> _defaultBackgroundBackend(String? account) async {
  final Directory dir;
  try {
    dir = await AppDirs.documents();
  } catch (e) {
    debugPrint('PushUseCase: background path_provider unavailable: $e');
    return null;
  }
  final dbPath = await notificationDbPath(dir.path, account);
  if (dbPath == null) return null;
  return (await openStoredAccount(dbPath, account: account)).$2;
}

/// purpose: Best-effort dismissal of the tray notification once a
/// background action completes. Uses a fresh plugin instance since this
/// isolate never called [PushUseCase.init]. Failure here must never
/// surface — the reply/mark-read call above already succeeded (or this
/// wouldn't have been reached), so a notification lingering a little
/// longer is cosmetic, not a correctness problem.
void _cancelBackgroundNotification(String roomId) {
  try {
    FlutterLocalNotificationsPlugin().cancel(id: roomId.hashCode);
  } catch (e) {
    debugPrint('PushUseCase: background notification cancel failed: $e');
  }
}
