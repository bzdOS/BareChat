// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('login_named_tap_targets_test.dart', () {
    // The login screen's three pointer targets named by the tap-scale pass must
    // carry Material's 48x48 minimum: the show/hide-password eye, the
    // "Forgot password?" link and the "Advanced sign-in options" disclosure.
    // Measured the same way scripts/check_ui_snapshot.py measures a tap target:
    // the semantics node's LOGICAL rect, at DPR 1.0.
    Future<void> pumpLogin(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      await AppSettings.init(loadWebConfigFile: false);
      tester.view.physicalSize = const Size(1280, 800);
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

    testWidgets('the named login controls are at least 48x48', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final semantics = tester.ensureSemantics();
      await pumpLogin(tester);

      final targets = <String, Finder>{
        'show/hide password': find.ancestor(
          of: findGlyph(BCIcons.eye),
          matching: find.byType(IconButton),
        ),
        'Forgot password?': find.ancestor(
          of: find.text('Forgot password?'),
          matching: find.byType(TextButton),
        ),
        'Advanced sign-in options': find.ancestor(
          of: find.text('Advanced sign-in options'),
          matching: find.byType(TextButton),
        ),
      };

      for (final entry in targets.entries) {
        expect(entry.value, findsOneWidget, reason: entry.key);
        final size = tester.getSize(entry.value);
        final rect = tester.getSemantics(entry.value).rect;
        final dpr = tester.view.devicePixelRatio;
        expect(
          size.width,
          greaterThanOrEqualTo(48.0),
          reason: '${entry.key}: widget box width ${size.width} < 48',
        );
        expect(
          size.height,
          greaterThanOrEqualTo(48.0),
          reason: '${entry.key}: widget box height ${size.height} < 48',
        );
        expect(
          rect.width / dpr,
          greaterThanOrEqualTo(48.0),
          reason: '${entry.key}: semantics width ${rect.width / dpr}dp < 48',
        );
        expect(
          rect.height / dpr,
          greaterThanOrEqualTo(48.0),
          reason: '${entry.key}: semantics height ${rect.height / dpr}dp < 48',
        );
      }
      semantics.dispose();
      debugDefaultTargetPlatformOverride = null;
    });
  });

  group('login_sign_in_tap_target_test.dart', () {
    // Sign-in button must be at least 48x48 (Semantics rect).
    Future<void> pumpLogin(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      await AppSettings.init(loadWebConfigFile: false);
      tester.view.physicalSize = const Size(1280, 800);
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

    testWidgets('sign-in button is at least 48dp (Semantics rect)', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      await pumpLogin(tester);
      final button = find.byKey(LoginKeys.signIn);
      expect(button, findsOneWidget);

      final semantics = tester.ensureSemantics();
      final rect = tester.getSemantics(button).rect;
      final dpr = tester.view.devicePixelRatio;
      expect(rect.width / dpr, greaterThanOrEqualTo(48.0));
      expect(rect.height / dpr, greaterThanOrEqualTo(48.0));
      debugDefaultTargetPlatformOverride = null;
      semantics.dispose();
    });
  });

  group('login_schema_ids_test.dart', () {
    // The login fields and the sign-in button carry the semantics ids from the
    // schema, so a stand scenario finds them by id and not by text.
    testWidgets('homeserver, username, password, sign-in expose schema ids', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      await AppSettings.init(loadWebConfigFile: false);
      tester.view.physicalSize = const Size(400, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCLogin(),
        ),
      );
      await tester.pumpAndSettle();
      for (final id in [
        LoginIds.homeserver,
        LoginIds.username,
        LoginIds.password,
        LoginIds.signIn,
      ]) {
        expect(find.bySemanticsIdentifier(id), findsOneWidget, reason: id);
      }
      handle.dispose();
    });
  });

  group('login_screen_trim_test.dart', () {
    // Login screen trim: Quick servers heading removed, single Forgot password,
    // homeserver-verifies subtitle removed.
    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      await AppSettings.init(loadWebConfigFile: false);
    });

    testWidgets('login screen trim counters', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCLogin(),
        ),
      );
      await tester.pumpAndSettle();

      final semantics = tester.ensureSemantics();
      final root =
          tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!;
      int count(String text) {
        int n = 0;
        void walk(SemanticsNode node) {
          final d = node.getSemanticsData();
          if (d.label.contains(text)) n++;
          // A merge boundary (withSemanticsId) already carries its
          // descendants' labels in its own data; the descendant nodes stay in
          // the tree but are not separate stops for a screen reader, so
          // counting them again would count one control twice.
          if (node.mergeAllDescendantsIntoThisNode) return;
          node.visitChildren((c) {
            walk(c);
            return true;
          });
        }

        walk(root);
        return n;
      }

      expect(count('Quick servers'), 0);
      expect(count('Forgot password?'), 1);
      expect(count('verifies your login'), 0);
      semantics.dispose();
    });
  });
}
