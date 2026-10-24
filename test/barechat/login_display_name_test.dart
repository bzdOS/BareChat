// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-ROOM-016: "Create account with display name containing spaces or
// multiple words" — "Register with display name containing spaces (e.g.,
// 'John Doe'); verify profile shows the entered display name...".
//
// A prior audit pass found the *backend* already fully supported this —
// RustSdkBackend.register()/BareChatBackend.register() both already took
// an optional `displayName` and applied it via the real, proven
// `setDisplayName` -> `barechat_set_display_name` FFI path right after a
// successful registration (see ffi_overrides.tpl.dart, spliced verbatim
// into the generated lib/barechat/backend/rust_sdk_backend.dart) — but the
// registration *form* itself (login.dart) never collected one or passed it
// through, so "Register with display name containing spaces" had no UI
// path to even attempt.
//
// The fix is UI-only (login.dart): a new "Display name (optional)"
// TextField in the registration form, wired through `_attemptRegister` to
// `register(..., displayName: ...)` on the fast path, and to a follow-up
// `setDisplayName()` call after any UIA-fallback path (registerWithAuth has
// no such parameter of its own).
//
// This test pumps the real BCLogin widget (no backend/network call happens
// until the user actually submits, so this stays hermetic), switches it
// into registration mode, and checks the field exists, accepts a name with
// spaces intact, and is specifically absent in sign-in mode (there's
// nothing to register there).
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    // BCLoginController.initState reads AppSettings.homeserverListUrl
    // (_loadConfiguredServers) — needs AppSettings.store initialized, same
    // as the real app does in main() before ever showing this screen.
    await AppSettings.init(loadWebConfigFile: false);
  });

  Future<void> pumpLogin(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCLogin(),
      ),
    );
    await tester.pumpAndSettle();
  }

  // The form lives in a SingleChildScrollView taller than any reasonable
  // test viewport (it has a lot of content — quick-server chips, "remember
  // me", etc.) — scroll the target into view first so tap() lands on it
  // rather than an off-screen offset.
  Future<void> tapAfterScroll(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(
      finder,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'sign-in mode shows no display-name field (nothing to register)',
    (tester) async {
      await pumpLogin(tester);
      expect(find.text('Display name (optional)'), findsNothing);
    },
  );

  testWidgets(
    'switching to "No account? Register" reveals the optional display-name field',
    (tester) async {
      await pumpLogin(tester);
      await tapAfterScroll(tester, find.text('No account? Register'));
      expect(find.text('Display name (optional)'), findsOneWidget);
    },
  );

  // covers: REQ-ROOM-016
  testWidgets(
    'a name with internal spaces is entered and preserved verbatim, not trimmed/split',
    (tester) async {
      await pumpLogin(tester);
      await tapAfterScroll(tester, find.text('No account? Register'));

      final field = find.widgetWithText(TextField, 'Display name (optional)');
      await tester.scrollUntilVisible(
        field,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(field, findsOneWidget);
      await tester.enterText(field, 'John Doe');
      await tester.pump();

      final widget = tester.widget<TextField>(field);
      expect(widget.controller!.text, 'John Doe');
    },
  );

  testWidgets(
    'switching back to sign-in ("Already have an account? Login") hides the field again',
    (tester) async {
      await pumpLogin(tester);
      await tapAfterScroll(tester, find.text('No account? Register'));
      expect(find.text('Display name (optional)'), findsOneWidget);

      await tapAfterScroll(tester, find.text('Already have an account? Login'));
      expect(find.text('Display name (optional)'), findsNothing);
    },
  );
}
