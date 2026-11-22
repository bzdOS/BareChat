// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/finders.g.dart';

void main() {
  testWidgets('generated finders find a widget by identifier and by key', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Semantics(
            identifier: LoginIds.username,
            child: TextField(key: LoginKeys.username),
          ),
        ),
      ),
    );
    expect(LoginFinders.username, findsOneWidget);
    expect(LoginFinders.usernameByKey, findsOneWidget);
  });

  testWidgets('without the identifier the identifier finder finds nothing', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: TextField(key: LoginKeys.username)),
      ),
    );
    expect(LoginFinders.username, findsNothing);
    expect(LoginFinders.usernameByKey, findsOneWidget);
  });
}
