// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../data/environment_constants.dart';
import '../utils/barechat_tester.dart';

Future<void> finalLogout(WidgetTester widgetTester) =>
    widgetTester.startBareChatTest().then((tester) => tester._noop());

extension AuthFlows on BareChatTester {
  Future<void> _noop() async {}

  /// Login flow matching BareChat's actual UI:
  /// 1. Enter homeserver URL in first TextField
  /// 2. Enter username in second TextField
  /// 3. Enter password in third TextField
  /// 4. Tap "Sign in" FilledButton
  /// 5. Wait for post-login screen
  Future<void> login({
    String username = user1Name,
    String password = user1Pw,
  }) async {
    await waitFor('Sign in');
    // BareChat login form has 3 TextFields: homeserver(0), username(1), password(2)
    await enterText(TextField, 'http://$homeserver', index: 0);
    await enterText(TextField, username, index: 1);
    await enterText(TextField, password, index: 2);
    // Tap the "Sign in" FilledButton
    await tapOn('Sign in');
    // Wait for app to settle after login
    await tester.pumpAndSettle(const Duration(seconds: 10));
    // Dismiss any post-login dialogs (notifications, crypto setup, etc.)
    await _dismissDialogs();
  }

  Future<void> _dismissDialogs() async {
    // Dismiss "Push notifications not available" dialog
    if (await isVisible('Do not show again')) {
      await tapOn('Do not show again');
      await tester.pumpAndSettle();
    }
    // Dismiss "Skip" backup setup
    if (await isVisible('Skip')) {
      await tapOn('Skip');
      await tester.pumpAndSettle();
    }
    // Dismiss any other dialogs
    if (await isVisible('OK')) {
      await tapOn('OK');
      await tester.pumpAndSettle();
    }
  }

  static final Map<String, String> userPassphrases = {};

  Future<bool> ensureLoggedIn() async {
    if (await isVisible('Sign in') == false) return false;
    await login();
    return true;
  }
}
