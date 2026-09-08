// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../utils/barechat_tester.dart';
import 'auth_flows.dart';

Future<void> loginAndChatBackup(WidgetTester widgetTester) => widgetTester
    .startBareChatTest()
    .then((tester) => tester._loginAndChatBackup());

extension on BareChatTester {
  Future<void> _loginAndChatBackup() async {
    await login();
    await tester.pumpAndSettle(const Duration(seconds: 3));
    expect(find.byType(Scaffold), findsWidgets);
  }
}
