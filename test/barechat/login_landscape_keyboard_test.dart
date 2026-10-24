// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The login screen in landscape with the keyboard open.
//
// On a 1280x800 device held sideways the layout surface is 853x533 logical.
// Open the keyboard and the body is left with roughly 180 of them, and the
// wide layout put BOTH columns inside one scroll view: the taller column set
// the scroll extent for both of them, so reaching the fields underneath the
// keyboard dragged the wordmark and the first line of the introduction half
// out of the viewport, and the line the keyboard cut through was cut through
// the middle of its glyphs. The screenshot from the device shows exactly
// that — "Войти в BareChat" sliced across the top, the paragraph sliced again
// where the keyboard starts.
//
// What has to be true on that screen, and is checked here rather than argued
// about:
//
//  1. at rest, with the keyboard already up, the wordmark and the heading are
//     wholly inside the visible area — nothing is cut at the top edge;
//  2. focusing the homeserver field (what a user does next, and what the
//     platform does automatically) does not push either of them out;
//  3. the fields below the keyboard are reachable by scrolling.
//
// Geometry is the device's own: 1280x800 physical at 240dpi = 853x533
// logical, with a 300-logical-pixel keyboard — the same numbers
// login_short_viewport_fields_test.dart locks the portrait/short case down
// with, so the two files describe one device rather than two guesses.
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const physical = Size(1280, 800);
  const ratio = 1.5;
  const keyboardLogical = 300.0;

  Future<void> pumpLoginWithKeyboard(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettings.init(loadWebConfigFile: false);
    tester.view.physicalSize = physical;
    tester.view.devicePixelRatio = ratio;
    // The keyboard, in physical pixels — the same inset the platform reports
    // when the IME is up.
    tester.view.viewInsets = const FakeViewPadding(
      bottom: keyboardLogical * ratio,
    );
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);

    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCLogin(),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The bottom edge of what the user can actually see: the screen minus the
  /// keyboard. Anything crossing it is behind the keys.
  double visibleBottom(WidgetTester tester) =>
      tester.getSize(find.byType(MaterialApp)).height - keyboardLogical;

  void expectFullyVisible(WidgetTester tester, Finder finder, String what) {
    final rect = tester.getRect(finder);
    expect(
      rect.top,
      greaterThanOrEqualTo(0.0),
      reason: '$what starts above the top edge: $rect',
    );
    expect(
      rect.bottom,
      lessThanOrEqualTo(visibleBottom(tester)),
      reason:
          '$what runs into the keyboard: $rect, keyboard starts at '
          '${visibleBottom(tester)}',
    );
  }

  // `.last`: in English the app bar's title and this screen's own heading
  // carry the same sentence ("Sign in to BareChat"), so a bare text finder
  // would match both and measure whichever came first.
  final wordmark = find.text(L10nEn().appNameWordmark).last;
  final heading = find.text(L10nEn().loginSignInToBareChat).last;
  final homeserverField = find.byKey(const ValueKey('login_homeserver_field'));
  final usernameField = find.byKey(const ValueKey('login_username_field'));

  testWidgets('with the keyboard up, the wordmark and heading are whole', (
    tester,
  ) async {
    await pumpLoginWithKeyboard(tester);

    expectFullyVisible(tester, wordmark, 'the BareChat wordmark');
    expectFullyVisible(tester, heading, 'the "sign in to BareChat" heading');
  });

  testWidgets('focusing the homeserver field does not cut the top off', (
    tester,
  ) async {
    await pumpLoginWithKeyboard(tester);

    await tester.tap(homeserverField);
    await tester.pumpAndSettle();

    // What the device screenshot shows happening: the platform scrolls the
    // focused field into view, and with one scroll view around both columns
    // that scroll took the wordmark and the heading with it.
    expectFullyVisible(tester, homeserverField, 'the homeserver field');
    expectFullyVisible(tester, wordmark, 'the BareChat wordmark');
    expectFullyVisible(tester, heading, 'the "sign in to BareChat" heading');
  });

  testWidgets('reaching a field under the keyboard keeps the title whole', (
    tester,
  ) async {
    await pumpLoginWithKeyboard(tester);

    // What the device does next, and what the screenshot shows: the username
    // field is below the keyboard, so it has to be scrolled to — and with one
    // scroll extent for the whole wide layout that scroll took the top of the
    // screen out of view with it.
    await tester.ensureVisible(usernameField);
    await tester.pumpAndSettle();

    expectFullyVisible(tester, usernameField, 'the username field');
    expectFullyVisible(tester, wordmark, 'the BareChat wordmark');
    expectFullyVisible(tester, heading, 'the "sign in to BareChat" heading');
  });
}
