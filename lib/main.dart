// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_MAIN
/// purpose: App entry point.
/// Shows branded splash screen immediately (#3312 splash fix),
/// then initializes backend and switches to the main app.
/// intent: Desktop users saw a black screen for 1-3 minutes on startup
///   while Flutter init + backend init + first sync ran sequentially.
///   Now the splash renders on frame 1, init runs async.
/// END_MAIN

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:barechat/barechat/ui/open_link.dart';
import 'package:barechat/barechat/ui/add_account.dart' show addAccountRoute;
import 'package:barechat/barechat/app/account_record.dart';
import 'package:barechat/barechat/app/app_dirs.dart';
import 'package:barechat/barechat/app/app_output.dart';
import 'package:barechat/barechat/app/first_frame.dart';
import 'package:barechat/barechat/app/sign_out.dart';
import 'package:barechat/barechat/agent/domain/agent_log.dart';
import 'package:barechat/barechat/ui/room_location.dart';
import 'package:barechat/barechat/app/settings_keys.dart';
import 'package:barechat/barechat/features/dev_overlay.dart';
import 'package:barechat/barechat/features/windows_url_scheme.dart';
import 'package:barechat/barechat/perf_trace.dart';
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/app/desktop_prefs_store.dart';
import 'package:barechat/barechat/agent/hub/hub_core.dart';
import 'package:barechat/barechat/app/local_data_reset.dart';
import 'package:barechat/barechat/features/session_end_router.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/devtools/input_trace.dart';
import 'package:barechat/barechat/devtools/semantics_trace.dart';
import 'package:barechat/barechat/devtools/textinput_outgoing_probe.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/call_usecase.dart';
import 'package:barechat/barechat/diag_trace.dart';
import 'package:barechat/barechat/features/android_photo_picker.dart';
import 'package:barechat/barechat/features/focus_trace.dart';
import 'package:barechat/barechat/features/auto_hide_titlebar.dart';
import 'package:barechat/barechat/features/call_ringtone.dart';
import 'package:barechat/barechat/features/deep_links.dart';
import 'package:barechat/barechat/features/desktop_exit.dart';
import 'package:barechat/barechat/features/dev_diagnostics.dart';
import 'package:barechat/barechat/features/dev_inspect_server.dart';
import 'package:barechat/barechat/features/dev_test_login.dart';
import 'package:barechat/barechat/features/dev_vmservice.dart';
import 'package:barechat/barechat/startup.dart';
import 'package:barechat/barechat/features/edge_to_edge_navbar.dart';
import 'package:barechat/barechat/features/fold_state.dart';
import 'package:barechat/barechat/features/long_press_timeout.dart';
import 'package:barechat/barechat/features/screen_security.dart';
import 'package:barechat/barechat/features/share_intent_handler.dart';
import 'package:barechat/barechat/features/temp_cleanup.dart';
import 'package:barechat/barechat/features/window_theme.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/widgets/splash_screen.dart';
import 'package:barechat/config/build_info.dart';
import 'package:barechat/config/routes.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/utils/platform_infos.dart';
import 'package:barechat/widgets/fluffy_chat_app.dart';
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// REQ-PLAT-013: usage text for the second verify bullet ("run the
/// executable with an unrecognized flag; verify it prints a usage message
/// rather than launching the GUI unchanged").
const String kCliUsage =
    'Usage: barechat [--version]\n'
    '  --version    Print the app version and exit.';

/// REQ-PUSH-015/025: the flag `unifiedpush_android`'s own Android connector
/// (`UnifiedPushService.kt`'s `getEngine()`) hardcodes when it spins up a
/// headless `FlutterEngine` to run this app's own `main()` entrypoint in the
/// background — `DartExecutor.DartEntrypoint.createDefault()` +
/// `listOf("--unifiedpush-bg")` — specifically so `onMessage`/`onNewEndpoint`
/// can fire even after the OS has fully killed the app process. This is not
/// a user-facing CLI invocation; it must be let through to the normal
/// startup sequence untouched, not treated as an unrecognized flag (see
/// [cliArgsResult]'s own doc comment for why that distinction is load-
/// bearing here).
const String kUnifiedPushBackgroundArg = '--unifiedpush-bg';

/// REQ-PLAT-013: pure CLI-arg decision logic, pulled out of [main] so it's
/// testable without actually exiting the test process (`dart:io`'s `exit()`
/// can't be caught/mocked). Returns the (exit code, message to print) for
/// `--version` or an unrecognized flag, or null when [main] should continue
/// into the normal GUI launch.
@visibleForTesting
Future<(int, String)?> cliArgsResult(List<String> args) async {
  if (args.contains('--version')) {
    // REQ-PLAT-036 also flags this string as one of several hardcoded
    // version literals — read it the same dynamic way the About dialog
    // already does (PlatformInfos.getVersion(), backed by
    // PackageInfo.fromPlatform()) instead of a literal that goes stale the
    // next time pubspec.yaml's version is bumped.
    return (0, 'BareChat v${await PlatformInfos.getVersion()}');
  }
  if (args.contains(kUnifiedPushBackgroundArg)) {
    // REQ-PUSH-015: without this check, `main()` treated this internal
    // headless-relaunch flag as an unrecognized argument and called
    // `exit(64)` (see below) before the app ever reached
    // `UnifiedPush.initialize()` — unconditionally killing the whole
    // process on every single headless background wake, not merely racing
    // it. Falling through to `return null` here makes this flag behave
    // exactly like no arguments at all: continue into the normal splash/
    // backend-init sequence, which is what actually lets `onMessage`/
    // `onNewEndpoint` have a chance to fire in that engine instance.
    return null;
  }
  if (args.length == 1 && isAppLink(args.single)) {
    // The system starts a closed app with the link it was asked to open
    // (Windows, Linux); [DeepLinkHandler] takes it from there. The answer to
    // a sign-in carries its key: the argument is never printed.
    return null;
  }
  if (args.isNotEmpty) {
    // No other command-line argument is recognized — print usage
    // instead of silently falling through to the normal GUI launch
    // unchanged (the exact gap the requirement's own verify text names).
    // 64 is EX_USAGE per BSD sysexits.h, the conventional exit code for
    // command-line usage errors.
    return (64, kCliUsage);
  }
  return null;
}

void main(List<String> args) {
  unawaited(
    runWithAppOutput(
      () => _start(args),
      offThread:
          !kIsWeb &&
          printsOffThread(
            release: kReleaseMode,
            platform: defaultTargetPlatform,
          ),
    ),
  );
}

Future<void> _start(List<String> args) async {
  // Start-up trace: markers only, no behaviour change. This device drew
  // a black window with the process alive (gfxinfo N2=0 frames over 20s, zero
  // im.barechat nodes in the dump, logcat silent), so the question is WHERE
  // start-up stops. debugPrint goes to logcat under the `flutter` tag, the
  // same channel the hello probe uses, so one logcat read compares the two:
  // if hello's first-frame marker appears and these stop early, the gap is
  // inside our start-up; if both stop at the same point, it is the stack.
  debugPrint('BAREMAIN 1 main entered');
  diagTrace('0 main entered');
  // REQ-PLAT-036 (FC #2493/#2509 "app reports as previous version"): read the
  // real, dynamically-derived version (PackageInfo, sourced from
  // pubspec.yaml at build time) instead of a hand-maintained literal that
  // silently goes stale on every version bump — see cliArgsResult above,
  // which already does this for --version.
  // Debug-only instrument: name each outgoing flutter/textinput method.
  debugPrint('BAREMAIN 2 before textinput probe');
  var bindingInitialized = false;
  try {
    WidgetsBinding.instance;
    bindingInitialized = true;
  } catch (_) {
    bindingInitialized = false;
  }
  if (!bindingInitialized) {
    installTextinputOutgoingProbe();
  }
  // REQ-PLAT-065: opt-in semantics trace; with BARECHAT_SEMANTICS_TRACE unset
  // this is a no-op and the stock binding is created below.
  SemanticsTrace.installBindingIfEnabled();
  WidgetsFlutterBinding.ensureInitialized();
  // A push wakes the engine with no window: no start-up step waits to draw.
  if (args.contains(kUnifiedPushBackgroundArg)) startWithoutFrames();
  // Before the first preferences read (see desktop_prefs_store.dart).
  DesktopPrefsStore.install();
  // The desktop exit-lifecycle hook (see desktop_exit.dart): registered as
  // early as the binding exists, so a window closed during start-up is torn
  // down like one closed later. No-op off desktop.
  DesktopExitController().init();
  // Ahead of the router's own observer: a content:/file: intent data uri is
  // never a route (see ForeignUriPushObserver).
  WidgetsBinding.instance.addObserver(ForeignUriPushObserver());
  debugPrint('BAREMAIN 3 binding ready');
  // REQ-MEDIA-039: opt into AndroidX's real Photo Picker contract for every
  // "Photos & Videos" pick, on devices that have one, instead of always
  // falling back to DocumentsUI's generic "Files" browser — see
  // android_photo_picker.dart's own doc comment for the on-device
  // root-cause this closes. Synchronous, cheap, and must run before any
  // picker use, so it belongs this early rather than alongside the
  // AppState()-dependent setup further down.
  enableAndroidPhotoPicker();
  // Focus trace: prints one line per focus change in debug builds, so a
  // keyboard that opens and closes again can be traced back to the node that
  // moved. No-op in release. See lib/barechat/features/focus_trace.dart for
  // why this lives in Dart and not in the Activity.
  FocusTrace.install();
  // Opt-in (BARECHAT_INPUT_TRACE=1) hardware-key trace; no-op otherwise.
  InputTrace.installHardwareKeys();
  // Build provenance, first line in the log: see lib/config/build_info.dart
  // for why (a device pass once spent a long stretch debugging a stale
  // binary, with nothing available to reveal that it was stale).
  bcDebug('build', {'buildId': kBuildId, 'stamped': !kBuildIdIsUnknown});
  debugPrint('BAREMAIN 4 prefs read done, dev surfaces next');
  final cli = await cliArgsResult(args);
  if (cli != null) {
    // Console (CLI) output is the product here, not logging: write it to
    // stdout directly rather than through print.
    stdout.writeln(cli.$2);
    exit(cli.$1);
  }
  DeepLinkHandler.instance.launchedWith(args);

  // REQ-MISC-008 (FC #1953/#1514/#716/#720/#755/#766, "[BUG]: Error
  // Widget"): previously there was no app-wide safety net for an uncaught
  // exception during widget build/rendering at all — no `ErrorWidget.builder`
  // override, no `FlutterError.onError`/`runZonedGuarded` — so any such
  // exception fell through to Flutter's bare default (a jarring red box in
  // debug, an unhelpful gray "Error" box in release) instead of a readable,
  // recoverable message consistent with the rest of the app's error
  // handling (see ui/utils.dart's friendlyError/ErrorHandler, already used
  // for network/sync errors).
  installGlobalErrorHandling();

  // REQ-THEME-002 (#51): peek at the persisted theme preference *before*
  // the first frame renders, so the splash itself shows in the user's
  // configured theme instead of Flutter's default light ThemeData. This is
  // a single plain SharedPreferences read — no network/config.json fetch
  // (that stays in AppSettings.init() below so it doesn't delay the splash
  // on web) — so it adds a few ms at most, negligible next to the backend
  // init the splash exists to paper over (#3312). Measured 2026-10-25 on
  // the Android test device (master f7e0a53, debug build, TEST_LOGIN auto-login):
  // BAREMAIN 1->9 (main entered -> first frame) = 2.5-2.6 s across 3
  // runs; AppSettings.init + AppState.init + AccountManager.load = ~0.4 s.
  // Not "multi-minute" on this device.
  final prefs = await SharedPreferences.getInstance();
  final splashThemeMode =
      ThemeMode.values.singleWhereOrNull(
        (m) => m.name == prefs.getString(PrefKeys.themeMode),
      ) ??
      ThemeMode.system;
  final splashOledMode = bcReadBool(prefs, SettingKeys.oledMode);

  // Show splash immediately — prevents black screen on desktop (#3312) —
  // now themed to match the persisted preference so dark-theme users never
  // see a light flash first (#51).
  debugPrint('BAREMAIN 5 before runApp splash');
  runApp(BCSplashScreen(themeMode: splashThemeMode, oledMode: splashOledMode));
  // The first frame waits for nothing: what the splash does not need starts
  // once it is drawn.
  await frameDrawn();

  // Debug-only introspection (see features/dev_diagnostics.dart). Registered
  // against this same SharedPreferences handle deliberately: a dump should
  // report what the *app* currently sees, not what a re-read of the file
  // would say, since the gap between those two is exactly the kind of bug
  // this channel exists to expose.
  DevCtl.instance.register(
    'prefs',
    () =>
        DevCtl.describeAll({for (final k in prefs.getKeys()) k: prefs.get(k)}),
  );
  unawaited(DevCtl.instance.start());
  // Platform-uniform companion to the file-poll protocol above: exposes the
  // same state (plus semantics-based find/activate) over the Dart VM
  // Service instead of adb/uiautomator (see dev_vmservice.dart). Debug-only,
  // same as DevCtl.instance.start().
  DevVmService.start();
  // Release-build equivalent of DevVmService: a localhost-only HTTP server
  // exposing the same state/semantics/activate/scroll surface as plain
  // JSON, gated on --dart-define=BARECHAT_INSPECT=true. See
  // lib/barechat/features/dev_inspect_server.dart for the protocol.
  unawaited(DevInspectServer.start());
  // Windows: the browser gives a sign-in back only to a program the registry
  // names. Off the UI thread, and nothing waits for it.
  if (Platform.isWindows) unawaited(Isolate.run(registerWindowsUrlSchemes));

  // REQ-L10N-003/REQ-SMALL-003: load intl's locale data for every bundled
  // locale (no argument = all of them) up front. Without this, `DateFormat`
  // (now used for message timestamps in message_bubble.dart — see
  // BCMessageBubble._fullTimestamp/_relativeTime) throws a
  // LocaleDataException for every locale except the compiled-in default the
  // first time it's asked to format for it.
  await initializeDateFormatting();

  loadFonts();
  await RustSdkBackend.preload();
  await frameDrawn();

  debugPrint('BAREMAIN 6 splash up, entering settings init');
  final settingsError = await runStartupSteps([
    () => startupStep(() async => AppSettings.init()),
  ], () => main(const []));
  if (settingsError != null) {
    runApp(settingsError);
    return;
  }
  debugPrint('BAREMAIN 7 settings init done');
  diagTrace('7 settings init done');
  String? dbPath;
  String? docsPath;
  // A missing or unreadable data directory (for example HOME moved) used to
  // be swallowed here, leaving the store path unset and the splash up with no
  // word on what was wrong: it now ends in the start-up error screen.
  final dirError = await runStartupSteps([
    () => startupStep(() async {
      final dir = await AppDirs.documents();
      docsPath = dir.path;
      dbPath = await resolveStartupDbPath(dir.path);
    }),
  ], () => main(const []));
  if (dirError != null) {
    runApp(dirError);
    return;
  }
  // Freeze/delay diagnosis (lib/barechat/perf_trace.dart): started before the
  // first FFI call so every synchronous call of the Rust core is timed. In the
  // documents directory itself, not the store's: the store directory follows
  // the active account.
  final docs = docsPath;
  if (docs != null) unawaited(PerfTrace.start(docs));
  if (docs != null) diagTraceDir = docs;
  // The agent's own log (lib/barechat/agent/domain/agent_log.dart).
  if (docs != null) unawaited(AgentLog.start(docs));
  diagTrace('7b dbPath=$dbPath');

  // What the start-up error screen offers when the store cannot be opened.
  Future<Widget?> storeSteps(List<Future<void> Function()> steps) =>
      runStartupSteps(
        steps,
        () => main(const []),
        hubUnsent: () => HubCore.instance.unsentIfOpen(),
        onReset: docs == null
            ? null
            : () async {
                await resetLocalData(
                  docsDir: docs,
                  prefs: prefs,
                  hub: HubCore.instance,
                );
                main(const []);
              },
      );
  // With no session there is nothing to restore: the sign-in form does not
  // wait for secure storage, a sign-in pressed early does.
  BareChatBackend().openSignedOutStoreBeside = signInFormIsFirst(
    localMode: prefs.getBool(PrefKeys.localMode) ?? false,
    hasAccounts:
        prefs.getStringList(kAccountRecordsPrefKey)?.isNotEmpty ?? false,
    launchRoute: PlatformDispatcher.instance.defaultRouteName,
  );
  final initError = await storeSteps([
    frameDrawn,
    () => startupStep(
      () async => AppState().init(dbPath: dbPath),
      timeout: appInitStepTimeout,
    ),
    frameDrawn,
    () => startupStep(() async => AccountManager().load(docsDir: docs)),
  ]);
  if (initError != null) {
    runApp(initError);
    return;
  }
  // An automated desktop run (the Windows UX audit) cannot type credentials
  // into three text fields reliably, so it names a file instead and the app
  // signs in from it here. Placed after the two lines above because a login
  // needs both: a backend that has been init()ed, and accounts loaded.
  // Inert unless BARECHAT_TEST_LOGIN is set, which a normal launch never does,
  // and it fails to the login screen rather than throwing.
  await runTestLoginIfRequested();
  diagTrace('7e test login step done');
  // REQ-AUTH-004/REQ-PUSH-008: resume background sync for every registered
  // account other than the one AppState().init just restored, so a cold
  // start with multiple signed-in accounts doesn't leave every account but
  // the first dark (no sync, no notifications) until manually switched to —
  // deliberately not awaited, since a slow/offline secondary account's
  // login-restore should never delay first paint of the primary account's
  // own chat list.
  unawaited(AccountManager().startBackgroundSyncForOtherAccounts());
  // REQ-PLAT-020: warm the Android system long-press delay in the
  // background — deliberately not awaited, so a slow platform-channel
  // round trip never delays first paint; BCLongPress falls back to
  // Flutter's own default duration until this resolves.
  unawaited(SystemLongPress.init());

  // REQ-PLAT-039: start listening for a live Android FoldingFeature signal
  // (see lib/barechat/features/fold_state.dart) so AdaptiveChatShell can
  // react to a real unfold event, not just this window's width — a no-op
  // on every other platform, and harmless to start even before any chat
  // shell has mounted (the stream just has no listeners of its own until
  // one does).
  FoldState.init();

  // REQ-THEME-017 (#2453): apply the persisted "hide app content in
  // recents" preference on launch, and keep it live-updated whenever the
  // setting changes (ScreenSecurity.apply no-ops when the value is
  // unchanged, so this costs nothing on the many unrelated AppState
  // notifications — e.g. mute toggles, other settings — that fire too).
  ScreenSecurity.apply(AppState().boolOf(SettingKeys.hideRecentsPreview));
  AppState().addListener(() {
    ScreenSecurity.apply(AppState().boolOf(SettingKeys.hideRecentsPreview));
  });

  // Read the build-time switch that decides whether the accessibility overlay
  // is in the tree at all, before the first frame builds anything: an audit
  // capture is taken from a debug build, and without this the overlay lands in
  // the frame on top of the composer. One channel call on launch, cached in
  // DevOverlay; see lib/barechat/features/dev_overlay.dart.
  diagTrace('7f before DevOverlay.load');
  await DevOverlay.load();
  diagTrace('7g DevOverlay.load done');

  // REQ-THEME-028 (#56): once "Transparent navigation bar (Android)" is on,
  // actually request edge-to-edge SystemUiMode so content genuinely draws
  // behind the transparent bar, instead of only shipping the bar's
  // color/contrast half. No-op on every platform but Android, and a no-op
  // whenever the setting is off (EdgeToEdgeNavBar.apply returns immediately
  // in that case, so this costs nothing on the many unrelated AppState
  // notifications that fire too, and leaves the off state untouched).
  EdgeToEdgeNavBar.apply(AppState().boolOf(SettingKeys.transparentNavBar));
  AppState().addListener(() {
    EdgeToEdgeNavBar.apply(AppState().boolOf(SettingKeys.transparentNavBar));
  });

  // REQ-PLAT-005 (#3319): re-apply the persisted "Window theme" choice on
  // every launch (a fresh process starts with GTK's own default, un-forced
  // theme regardless of what was chosen last time) — no-ops on every
  // platform but Linux, see WindowTheme.apply.
  unawaited(WindowTheme.apply(AppState().stringOf(SettingKeys.windowTheme)));

  // REQ-PLAT-005 (#3319 remainder): same reasoning as the window-theme
  // re-apply above, for the "auto-hide title bar" convergent/mobile-Linux
  // mode setting — no-ops on every platform but Linux, see
  // AutoHideTitlebar.apply.
  unawaited(
    AutoHideTitlebar.apply(AppState().boolOf(SettingKeys.autoHideTitlebar)),
  );

  // REQ-MEDIA-031 (issue #2592): sweep media-related temp/cache files that
  // have no eviction of their own — the encrypted-media decrypt cache
  // (Rust-side, see BareChatBackend.pruneMediaCache) and per-room
  // notification-avatar JPEGs (see TempCleanup). Fire-and-forget: this must
  // never delay startup, and a failure here is not worth surfacing to the
  // user.
  unawaited(_pruneMediaCaches());

  // Switch to the real app
  debugPrint('BAREMAIN 8 before runApp App');
  diagTrace('8 before runApp App');
  runApp(const App());
  // A store left opening beside the sign-in form that fails ends on the same
  // start-up error screen.
  unawaited(showStoreFailure(BareChatBackend().storeReady, storeSteps, runApp));
  // REQ-AUTH-013 (hard logout, no requirement of its own): server-ended session (hard logout) -> same local cleanup as
  // the explicit logout, then the sign-in screen with a short notice.
  // Soft end (core says keep_account): nothing is wiped; the sign-in screen
  // opens for that account with its id and server prefilled.
  routeOnSessionEnd(
    signal: BareChatBackend().onSessionEnded,
    // The server ended this session itself: nothing to tell the user about it.
    endSession: () async => signOutAccount('401'),
    goToSignInKeepAccount: (end) {
      AccountManager().beginReauth(BareChatBackend().userId);
      PerfTrace.authEvent('signin_shown');
      App.router.go('/bc/login');
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final ctx = App.router.routerDelegate.navigatorKey.currentContext;
        if (ctx == null || !ctx.mounted) return;
        ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(
          SnackBar(content: Text(L10n.of(ctx).sessionExpiredSignInAgain)),
        );
      });
    },
    goToSignIn: () {
      PerfTrace.authEvent('signin_shown');
      App.router.go('/bc/login');
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final ctx = App.router.routerDelegate.navigatorKey.currentContext;
        if (ctx == null || !ctx.mounted) return;
        ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(
          SnackBar(content: Text(L10n.of(ctx).sessionEndedSignIn)),
        );
      });
    },
  );
  WidgetsBinding.instance.addPostFrameCallback((_) {
    debugPrint('BAREMAIN 9 first frame rendered');
    diagTrace('9 first frame rendered');
  });

  // REQ-CALL-002: surface a real incoming-call UI. AppState().calls is the
  // one CallUseCase singleton for the whole app (see its own doc comment);
  // this is the ONLY place anything ever navigates to BCCallScreen with
  // `incoming: true` — there's no other path that turns an `m.call.invite`
  // into a screen the user can actually see and answer/decline.
  AppState().calls.onIncomingCall = (call) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      try {
        App.router.push(
          roomLocation(call.roomId, suffix: '/call'),
          extra: CallFromApp.incoming(callId: call.callId, video: call.video),
        );
      } catch (_) {}
    });
  };
  // Ring for exactly as long as the call is actually ringing — tied to the
  // real call lifecycle (not a fixed timer), so it stops the instant the
  // call is answered (locally or by timeout/decline) elsewhere.
  AppState().calls.lifecycle.addListener(() {
    if (AppState().calls.lifecycle.value == CallLifecycle.ringing) {
      unawaited(CallRingtone.start());
    } else {
      unawaited(CallRingtone.stop());
    }
  });

  // FC #427: honor im.barechat://chat/<roomId> links (open the room).
  // REQ-MISC-005 (FC #154): the optional [eventId] — from a matrix.to/
  // matrix: deep link that named a specific event, via
  // DeepLinkHandler._targetFromUri — is threaded through as `?event=<id>`
  // so lib/config/routes.dart's `:roomid` route lands BCChatView on that
  // exact event (initialEventId), same as message_bubble.dart's in-app
  // matrix.to tap handling already does.
  void navigateToRoom(String roomId, [String? eventId]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(openLinkTarget(App.router, roomId, eventId));
    });
  }

  DeepLinkHandler.instance.resumeSignIn = () {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      App.router.push(addAccountRoute);
    });
  };
  DeepLinkHandler.instance.start(
    navigateToRoom,
    unknown: () => WidgetsBinding.instance.addPostFrameCallback(
      (_) => sayLinkUnknown(App.router),
    ),
  );

  // REQ-MEDIA-020/041 (issues #1742/#971/#559/#1485): a file/text shared
  // into BareChat from the OS share sheet must show a room-picker, not
  // silently default to whatever room was last open. Covers both a cold
  // start via the share sheet (consumeInitialShare) and a share arriving
  // while the app is already running (onShare's stream).
  List<SharedMediaFile>? pendingShare;
  void handleShare(List<SharedMediaFile> files) {
    if (files.isEmpty) return;
    if (!BareChatBackend().isLoggedIn) {
      // Nowhere to share to yet — hold onto it until login completes,
      // mirroring DeepLinkHandler's own pending-until-logged-in pattern.
      pendingShare = files;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      try {
        App.router.push('/bc/share-target', extra: files);
      } catch (_) {}
    });
  }

  // Only subscribe where the plugin actually exists. On desktop it does not
  // (receive_sharing_intent declares android+ios only), and merely LISTENING
  // there logs a MissingPluginException at every startup that no `onError:`
  // can suppress — see ShareIntentHandler.isSupported for why the failure is
  // not catchable at this call site. Confirmed on a release Linux build.
  if (ShareIntentHandler.isSupported) {
    unawaited(ShareIntentHandler.consumeInitialShare().then(handleShare));
    ShareIntentHandler.onShare.listen(handleShare, onError: (Object _) {});
  }

  AppState().addListener(() {
    if (BareChatBackend().isLoggedIn) {
      DeepLinkHandler.instance.onLoggedIn(navigateToRoom);
      final pending = pendingShare;
      if (pending != null) {
        pendingShare = null;
        handleShare(pending);
      }
    }
  });
}

/// REQ-MISC-008: installs the app-wide error safety net. Split out of
/// `main()` as its own top-level function so a widget test can call it
/// directly without pulling in `main()`'s backend-init/splash-screen side
/// effects.
///
/// `ErrorWidget.builder` is what actually replaces Flutter's default
/// red-box(debug)/gray-box(release) fallback for a widget that threw during
/// build. Deliberately does NOT also install a `FlutterError.onError`
/// override: the framework's own default (`FlutterError.presentError`,
/// which this would have just re-implemented byte-for-byte) already logs
/// every such error, and blindly overwriting the *current* `onError` — as
/// an earlier version of this fix did — silently discards whatever handler
/// was already installed there. In production that's only ever the
/// framework default, so it happened not to matter yet, but
/// `flutter_test`'s own `TestWidgetsFlutterBinding` installs its own
/// `onError` per test (to power `tester.takeException()`) and a global
/// override stomping on that broke every widget test in the suite that
/// exercises a build exception, caught here specifically because this
/// fix's own test does exactly that.
void installGlobalErrorHandling() {
  ErrorWidget.builder = (FlutterErrorDetails details) {
    // Purely defensive: this can run before any MaterialApp/Directionality
    // ancestor exists in the tree (e.g. an exception thrown while building
    // the very first frame), so — same as Flutter's own default
    // ErrorWidget — this must not assume one is available (no Theme.of/
    // Directionality.of; an explicit Directionality is supplied instead).
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Container(
        alignment: Alignment.center,
        color: BCTokens.light.redSoft,
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            BCIcon(BCIcons.alert, color: BCTokens.light.red, size: 32),
            const SizedBox(height: 8),
            Text(
              'Something went wrong displaying this.',
              textAlign: TextAlign.center,
              style: TextStyle(color: BCTokens.light.red),
            ),
            if (kDebugMode) ...[
              const SizedBox(height: 4),
              Text(
                details.exceptionAsString(),
                textAlign: TextAlign.center,
                style: TextStyle(color: BCTokens.light.red, fontSize: 11),
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ],
        ),
      ),
    );
  };
}

/// REQ-MEDIA-031: prune the encrypted-media decrypt cache (7 days /
/// 500MB caps — generous enough to keep recently-viewed attachments a
/// cache hit across a normal session, small enough not to let a
/// long-running install accumulate gigabytes of stale decrypted media) and
/// stale per-room notification-avatar temp files. Each half is independent
/// and best-effort — either can fail (e.g. no filesystem access yet on a
/// fresh install) without affecting the other or the app's startup.
///
/// This purges the CACHE only. The permanent encrypted media archive
/// (docs/adr-local-history.md D6) lives in a different directory that
/// pruneMediaCache is never pointed at; only the owner's explicit
/// "Delete media archive" action in settings removes it.
Future<void> _pruneMediaCaches() async {
  try {
    await BareChatBackend().pruneMediaCache(
      maxAgeSecs: 7 * 24 * 3600,
      maxTotalMb: 500,
    );
  } catch (_) {}
  try {
    await TempCleanup.pruneNotificationAvatars(await AppDirs.temporary());
  } catch (_) {}
  try {
    await TempCleanup.pruneVoiceTemp(Directory.systemTemp);
  } catch (_) {}
  try {
    await TempCleanup.pruneOpened(await AppDirs.temporary());
  } catch (_) {}
}
