import 'package:flutter/material.dart';
// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter_test/flutter_test.dart';

import '../utils/barechat_tester.dart';
import 'auth_flows.dart';

Future<void> basicMessaging(WidgetTester widgetTester) => widgetTester
    .startBareChatTest()
    .then((tester) => tester._basicMessaging());

extension on BareChatTester {
  Future<void> _basicMessaging() async {
    await login();
    // Verify app is running
    await tester.pumpAndSettle(const Duration(seconds: 3));
    expect(find.byType(Scaffold), findsWidgets);
  }
}
