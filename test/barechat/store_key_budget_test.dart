// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Property: the store-key budget is long enough for the first Android keystore
// initialisation, and the start-up step that wraps it waits longer still, so
// the key budget (not the generic step ceiling) decides first.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/startup.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // START_STORE_KEY_BUDGET_TEST
  // purpose: pin the default key budget and its relation to the init step timeout.
  // intent: a 5 s budget turned a slow first keystore init into an error screen in ~3 of 10 launches.
  // input: none; reads the untouched defaults.
  // output: test results.
  // sideEffects: none.
  test('default store-key budget is at least 60 seconds', () {
    expect(BareChatBackend().storeKeyTimeout, greaterThanOrEqualTo(const Duration(seconds: 60)));
  });

  test('the app-init start-up step outlasts the store-key budget', () {
    expect(appInitStepTimeout, greaterThan(BareChatBackend().storeKeyTimeout));
  });
  // END_STORE_KEY_BUDGET_TEST
}
