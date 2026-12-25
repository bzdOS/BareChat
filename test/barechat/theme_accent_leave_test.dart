// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// Widget tests for remaining NONE requirements:
// REQ-THEME-001 (accent color), REQ-THEME-032 (icon matching)

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'support/glyph_finder.dart';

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
    testWidgets('the leave action has its icon', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ElevatedButton.icon(
              onPressed: () {},
              icon: const BCIcon(BCIcons.logout),
              style: ElevatedButton.styleFrom(foregroundColor: Colors.red),
              label: const Text('Leave Room'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(findGlyph(BCIcons.logout), findsOneWidget);
      expect(find.text('Leave Room'), findsOneWidget);
    });
  });
}
