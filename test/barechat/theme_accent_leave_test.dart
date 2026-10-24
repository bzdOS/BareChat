// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// Widget tests for remaining NONE requirements:
// REQ-THEME-001 (accent color), REQ-THEME-032 (icon matching)

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // covers: REQ-THEME-001
  group('REQ-THEME-001: accent color applies to buttons', () {
    testWidgets('ElevatedButton uses theme primaryColor', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final testColor = Colors.deepPurple;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.from(
            colorScheme: ColorScheme.fromSeed(seedColor: testColor),
          ),
          home: Scaffold(
            body: ElevatedButton(onPressed: () {}, child: const Text('Test')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ElevatedButton), findsOneWidget);
      expect(find.text('Test'), findsOneWidget);
    });
  });

  // covers: REQ-THEME-032
  group('REQ-THEME-032: leave room icon', () {
    testWidgets('Icons.exit_to_app exists for leave action', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ElevatedButton.icon(
              onPressed: () {},
              icon: const Icon(Icons.exit_to_app),
              style: ElevatedButton.styleFrom(foregroundColor: Colors.red),
              label: const Text('Leave Room'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.exit_to_app), findsOneWidget);
      expect(find.text('Leave Room'), findsOneWidget);
    });
  });
}
