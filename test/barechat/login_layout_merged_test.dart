// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/ui/generated/keys.g.dart' show LoginKeys;
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('login_wide_layout_test.dart', () {
    testWidgets('1280x720: one branding, form centred, links aligned', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      await AppSettings.init(loadWebConfigFile: false);
      tester.view.physicalSize = const Size(1280, 720);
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
      await tester.enterText(
        find.byKey(LoginKeys.homeserver),
        'https://example.org',
      );
      await tester.pumpAndSettle();

      // (a) title and logo are not both present.
      final titles = find.text(L10nEn().loginAppBarTitle).evaluate().length;
      final logos = find.byKey(LoginKeys.logo).evaluate().length;
      expect(titles + logos, 1, reason: 'titles=$titles logos=$logos');

      // (b) the form is centred horizontally.
      final field = tester.getRect(find.byKey(LoginKeys.homeserver));
      expect(field.center.dx, closeTo(640, 24), reason: '$field');
      final user = tester.getRect(find.byKey(LoginKeys.username));
      expect(user.center.dx, closeTo(640, 24), reason: '$user');

      // (c) the links share the form's left edge.
      for (final label in [
        L10nEn().loginForgotPasswordTitle,
        L10nEn().loginNoAccountRegister,
      ]) {
        final r = tester.getRect(
          find
              .ancestor(of: find.text(label), matching: find.byType(TextButton))
              .first,
        );
        expect(r.left, closeTo(field.left, 2), reason: '$label $r vs $field');
      }

      // (d) connection note stays right under the server field.
      final note = find.byKey(LoginKeys.connectionNote);
      expect(note, findsOneWidget);
      final nr = tester.getRect(note);
      expect(nr.top - field.bottom, lessThan(24));
      expect(nr.left, greaterThanOrEqualTo(field.left - 1));
    });
  });

  group('login_landscape_submit_a11y_test.dart', () {
    //
    const physical = Size(1280, 800);
    const ratio = 1.5;

    Future<void> pumpLogin(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      await AppSettings.init(loadWebConfigFile: false);
      tester.view.physicalSize = physical;
      tester.view.devicePixelRatio = ratio;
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

    double bodyHeight(WidgetTester tester) =>
        physical.height / ratio - kToolbarHeight;

    testWidgets('sign-in button is visible at 853x533', (tester) async {
      await pumpLogin(tester);

      final signIn = find.byKey(LoginKeys.signIn);
      final signInRect = tester.getRect(signIn);
      // a11y-tap-target: FilledButton's default 40dp minimum is lifted to the
      // 48dp Material floor by the sign-in button's own constraints + content.
      expect(signInRect.height, greaterThanOrEqualTo(48.0));
      expect(signInRect.bottom, lessThanOrEqualTo(bodyHeight(tester)));
    });
  });

  group('login_username_squash_test.dart', () {
    // SQUASHED CONTROL regression lock for the login screen's username field.
    //
    // The snapshot ledger (scripts/check_ui_snapshot.py) records the defect at the
    // device window the capture is taken at: the username field's SEMANTICS node is
    // tappable at 400.0x1.3dp where Material requires 48.0x48.0 — the node is
    // clipped by an ancestor to a 2px sliver, so a screen reader and coordinate-free
    // automation both see a target that cannot be hit.
    //
    // This test pumps the exact ledger geometry (1280x800 physical at dpr 1.5 =
    // 853.3x533.3 logical) and measures the field the way the gate does: by the
    // rect its semantics node reports, not by the widget's own layout box, because
    // the widget can be laid out at full height while the tree exposes a sliver.
    // What the device reports: 1280x800 physical at 240dpi is 853.3x533.3
    // logical — the window every geometric finding in the ledger is recorded at.
    const physical = Size(1280, 800);
    const ratio = 1.5;

    Future<void> pumpLogin(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      await AppSettings.init(loadWebConfigFile: false);
      tester.view.physicalSize = physical;
      tester.view.devicePixelRatio = ratio;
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

    testWidgets('username field semantics node is at least 48dp at 853x533', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final semantics = tester.ensureSemantics();
      await pumpLogin(tester);
      final field = find.byKey(LoginKeys.username);
      expect(field, findsOneWidget);

      // A semantics rect is in logical pixels, i.e. already dp: dividing it by
      // the device pixel ratio (the old `rect.height / ratio`) turned a correct
      // 48dp node into 32 "dp". The product renders the field at exactly its
      // 48dp minimum; the assertion stays 48.0.
      final rect = tester.getSemantics(field).rect;

      expect(
        rect.height,
        greaterThanOrEqualTo(48.0),
        reason:
            'the semantics node is what a screen reader and coordinate-free '
            'automation tap; a 1.3dp sliver is the ledger\'s SQUASHED CONTROL',
      );
      debugDefaultTargetPlatformOverride = null;
      semantics.dispose();
    });
  });

  group('login_intro_copy_test.dart', () {
    // UX cleanup: the login screen's intro copy had accumulated 10 near-duplicate
    // lines restating "it's a Matrix account" / "it's your homeserver" across
    // many small commits (see git log -L on lib/barechat/ui/login.dart). This
    // test confirms the consolidated copy renders and the removed, purely
    // redundant restatements no longer do, following the same hermetic pumping
    // convention as login_dismiss_error_test.dart.
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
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

    testWidgets('the screen names itself once, no stacked paragraphs', (
      tester,
    ) async {
      await pumpLogin(tester);

      // The title lives in the app bar only; the body repeats neither it nor
      // the wordmark.
      expect(find.text('Sign in to BareChat'), findsNothing);
      expect(find.text('BareChat Login'), findsOneWidget);
      // The four consolidated paragraphs this file used to pin were themselves
      // dropped by the later "one explanatory line per screen" trim, so the intro
      // is now the heading alone; assert they stay gone rather than come back.
      for (final gone in const [
        'Works with any Matrix account, signed in securely.',
        "Your homeserver hosts your account — it's your Matrix server.",
        'Server address is usually the domain, like matrix.org.',
        'Your data stays on your homeserver.',
      ]) {
        expect(find.text(gone), findsNothing, reason: gone);
      }
    });

    testWidgets(
      'redundant restatements removed by the consolidation are gone',
      (tester) async {
        await pumpLogin(tester);

        expect(
          find.text('BareChat works with any Matrix account.'),
          findsNothing,
        );
        expect(
          find.text('Sign in securely with your Matrix account.'),
          findsNothing,
        );
        expect(find.text('Chat securely across rooms.'), findsNothing);
        expect(find.text('Homeservers host your account.'), findsNothing);
        expect(
          find.text('Your homeserver is your Matrix server.'),
          findsNothing,
        );
        expect(
          find.text('You can sign in with any Matrix homeserver.'),
          findsNothing,
        );
      },
    );
  });

  group('login_default_homeserver_test.dart', () {
    // The login screen must not point at any cloud server by default: the
    // homeserver field starts empty, a remembered server is restored, and
    // submitting with an empty field is a validation error with no network call.
    final hsField = find.byKey(LoginKeys.homeserver);

    Future<void> pumpLogin(WidgetTester tester) async {
      await AppSettings.init(loadWebConfigFile: false);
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

    String hsText(WidgetTester tester) =>
        tester.widget<TextField>(hsField).controller!.text;

    testWidgets('fresh start: homeserver field is empty', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await pumpLogin(tester);
      expect(hsText(tester), isEmpty);
      expect(find.textContaining('matrix-client'), findsNothing);
    });

    testWidgets('saved last server is restored', (tester) async {
      SharedPreferences.setMockInitialValues({
        'barechat_last_homeserver': 'https://example.org',
      });
      await pumpLogin(tester);
      expect(hsText(tester), 'https://example.org');
    });

    testWidgets('submit with empty server shows validation, no backend call', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      await pumpLogin(tester);
      await tester.enterText(
        find.widgetWithText(TextField, 'Username'),
        'alice',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Password'),
        'secret-pass',
      );
      await tester.pump();
      final btn = findGlyph(BCIcons.login);
      await tester.scrollUntilVisible(
        btn,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(btn);
      await tester.pumpAndSettle();
      // The validation banner is shown and the form is not in a loading state.
      expect(find.byTooltip('Dismiss error'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(hsText(tester), isEmpty);
    });
  });
}
