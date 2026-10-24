// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-AUTH-033 (requirements/map/auth_login.xml,
// requirements/audit/auth_login.xml, hub reg-timeout): "The app reliably
// lands on the main chat interface after a successful registration, on the
// first attempt — not only after killing and relaunching the app."
//
// The audit's own gap is explicit that the root cause is NOT isolated: two
// independent real-device repros show the account genuinely created (server
// confirms it, session.json on disk is complete) while the registration
// SCREEN itself never navigates away — a kill+relaunch then goes straight
// to the room list with no further input. The audit's own leading
// hypothesis names login.dart:406's `await BareChatBackend().startSync()`
// (the first statement of `_completeAuthSuccess`) as "the most likely place
// execution stalls" — but reading that call chain shows it can't actually
// be the culprit as written: `BareChatBackend.startSync()` is `Future<void>
// startSync() async { _sync.start(); }`, and `SyncUseCase.start()` itself
// calls `_backend.syncStart()` WITHOUT awaiting it (fire-and-forget) before
// returning synchronously — there is no slow network call anywhere in that
// particular awaited chain for a hang to occur in. So the true stall must
// be in some OTHER awaited step of `_completeAuthSuccess`'s tail (or deeper
// in the native FFI register call itself), never isolated on a real device
// and not reproducible here without one.
//
// What CAN be honestly pinned down, and is exactly what this test proves:
// `_completeAuthSuccess`'s entire post-registration tail (startSync,
// `AccountManager().addAccount(...)`, `AppState().setBool(...)`,
// `SharedPreferences`, then `context.go('/bc/rooms')`) has NO bound/timeout
// anywhere around it. If any single awaited step in that tail — for
// instance `AccountManager().addAccount()`'s own `_dbFor()` ->
// `getApplicationDocumentsDirectory()` platform-channel round trip, a
// plausible real stall point on a device under load — never resolves, the
// registration screen is stuck forever with no fallback: exactly the
// symptom's shape (account created, UI never leaves the form). This test
// simulates that one concrete, plausible external stall (the path_provider
// channel simply never answering) and shows there is nothing in the
// current code that keeps the app moving anyway.
//
// What this test does NOT prove: it does not identify or reproduce the
// EXACT statement that hangs on the real devices in the two repros (that
// was never isolated, per the audit's own gap) — only that the general
// shape of the defect ("some awaited step in this tail can stall with
// nothing bounding it, and the screen never recovers") is real and
// present in the current code, using a stall location that is a realistic
// candidate (disk/platform-channel I/O), not an invented one.
//
// Bounded by construction, not by luck: no step here waits on a real
// external timeout. The blocked platform channel is mocked to never
// respond, so the test itself only ever runs a small, fixed number of
// `tester.pump()` calls (never `pumpAndSettle()`, which would hang this
// suite waiting for a settle that structurally cannot happen) and asserts
// on the state after that fixed budget — it cannot itself hang.
import 'dart:async';

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/config/setting_keys.dart' as cfg;
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Registration always succeeds instantly and cleanly (mirrors "the account
/// is created" — the part of the requirement's goal that is NOT in
/// question): no UIA stage, no thrown error, a real userId immediately
/// available afterward, exactly the "M_USER_IN_USE on a second attempt"
/// world the requirement describes.
class _FakeRegisterBackend implements MatrixBackend {
  String? _userId;

  @override
  Future<String> discoverHomeserver(String input) async => input;

  @override
  Future<void> register(
    String hs,
    String user,
    String password, {
    String? displayName,
  }) async {
    _userId = '@newuser:example.org';
  }

  @override
  bool get isLoggedIn => _userId != null;

  @override
  String? get userId => _userId;

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await cfg.AppSettings.init(loadWebConfigFile: false);
    AccountManager.resetDocsDirCacheForTest();
    BareChatBackend.injectTestBackend(_FakeRegisterBackend());
    addTearDown(BareChatBackend.resetBackend);
    // Simulate a real, plausible external stall in the post-registration
    // tail: the path_provider platform channel is present but its call
    // never answers (a slow/unresponsive plugin channel on a real device,
    // rather than the "no channel at all" case account_manager.dart's own
    // `_resolveDocsDir` already handles via its try/catch — that path
    // throws immediately and falls back; this one never throws at all).
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          pathProviderChannel,
          (call) => Completer<Object?>().future,
        );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProviderChannel, null);
    });
  });

  Widget harness() {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(path: '/', builder: (context, state) => const BCLogin()),
        GoRoute(
          path: '/bc/rooms',
          builder: (context, state) =>
              const Scaffold(body: Text('fake room list screen')),
        ),
      ],
    );
    return MaterialApp.router(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    );
  }

  // covers: REQ-AUTH-033
  testWidgets(
    'a successful registration navigates to the room list within a bounded '
    'number of frames — not stuck on the registration form forever',
    (tester) async {
      tester.view.physicalSize = const Size(400, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(harness());
      // Safe to settle here: nothing has touched the (mocked-to-hang)
      // backend yet — this is purely L10n's own deferred-loading startup
      // (see chat_list_di_seam_test.dart's identical rationale), which
      // always resolves on its own.
      await tester.pumpAndSettle();

      // Switch into registration mode.
      await tester.ensureVisible(find.text('No account? Register'));
      await tester.pump();
      await tester.tap(find.text('No account? Register'));
      await tester.pump();

      await tester.enterText(
        find.widgetWithText(TextField, 'Homeserver'),
        'https://example.org',
      );
      await tester.pump();
      await tester.enterText(
        find.widgetWithText(TextField, 'Username'),
        '@newuser:example.org',
      );
      await tester.pump();
      await tester.enterText(
        find.widgetWithText(TextField, 'Password'),
        'a-strong-password',
      );
      await tester.pump();

      final createButton = find.widgetWithText(FilledButton, 'Create account');
      await tester.ensureVisible(createButton);
      await tester.pump();
      await tester.tap(createButton);

      // A generous, but strictly bounded, number of frame pumps — not
      // pumpAndSettle() (which would hang this suite forever against the
      // blocked platform channel above) and not a real-time sleep. 40
      // pumps of 250ms of simulated time is a full 10 simulated seconds,
      // comfortably past `_verifyHomeserver`'s own 400ms floor delay and
      // register()'s instant fake resolution.
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 250));
      }

      // The account WAS created (this is not in question — the fake
      // backend's register() resolved and set a real userId; a second
      // registration attempt against a real homeserver would be the
      // M_USER_IN_USE the requirement describes).
      expect(BareChatBackend().userId, '@newuser:example.org');

      // REQ-AUTH-033's actual claim: the app must have LEFT the
      // registration screen and reached the room list by now, on this
      // first attempt, without any further user action.
      expect(
        find.text('fake room list screen'),
        findsOneWidget,
        reason:
            'REQ-AUTH-033: registration succeeded (account created, '
            'userId present) but the UI never left the registration form — '
            'nothing in _completeAuthSuccess\'s tail bounds an awaited step '
            'that can stall, so the app is stuck on the form exactly like '
            'the two real-device repros this requirement documents',
      );
      expect(find.byType(BCLogin), findsNothing);

      // Cleanup, not assertion: reaching the room list starts the real
      // background sync loop (SyncUseCase's self-rescheduling periodic
      // Timer), which must be stopped before this testWidgets body returns
      // — flutter_test's own end-of-test invariant check
      // (`!timersPending`) runs before `addTearDown` callbacks fire for a
      // widget test, so stopping it there would be too late.
      BareChatBackend().stopSync();
    },
  );
}
