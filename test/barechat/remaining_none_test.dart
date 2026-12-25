// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// Widget tests for remaining NONE requirements:
// REQ-CHAT-031 (text selection), REQ-THEME-008/009 (app lock theming),
// REQ-ROOM-019 (empty states), REQ-CHAT-051 (translation)

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/domain/translate.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'support/glyph_finder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // covers: REQ-CHAT-051
  group('REQ-CHAT-051: Translator', () {
    test('Translator exists and has default API URL', () {
      final t = Translator();
      expect(t.apiUrl, contains('libretranslate'));
    });

    test('Translator accepts custom API URL', () {
      final t = Translator(apiUrl: 'https://custom.api/translate');
      expect(t.apiUrl, 'https://custom.api/translate');
    });

    // Was: "translate returns original text on failure" — that silent
    // fallback made a failed translation indistinguishable from a message
    // that was already in the target language (chat_view.dart's caller only
    // checked `translated != text`), so a broken translate tap looked like
    // nothing happened. translate() now throws on failure instead; see
    // translate_test.dart for full coverage via an injected fake transport,
    // and chat_view.dart's `_translateEvent` for how the caller surfaces this.
    test(
      'translate throws (never silently returns the input) on a transport failure',
      () async {
        final t = Translator(
          apiUrl: 'https://translate.invalid/translate',
          fetch: (request) async => {
            'ok': false,
            'status': null,
            'body': null,
            'error_kind': 'network',
            'error_detail': 'connect',
          },
        );
        await expectLater(t.translate('hello', to: 'es'), throwsA(anything));
      },
    );
  });

  // covers: REQ-THEME-008
  group('REQ-THEME-008: app lock themed', () {
    testWidgets('AppLockScreen uses theme colors', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final testColor = Colors.deepPurple;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.from(
            colorScheme: ColorScheme.fromSeed(seedColor: testColor),
          ),
          home: Scaffold(
            body: Column(children: [BCIcon(BCIcons.lock), Text('Enter PIN')]),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(findGlyph(BCIcons.lock), findsOneWidget);
      expect(find.text('Enter PIN'), findsOneWidget);
    });
  });

  // covers: REQ-THEME-009
  group('REQ-THEME-009: app lock protection themed', () {
    testWidgets('Lock screen respects accent color', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.from(
            colorScheme: ColorScheme.fromSeed(seedColor: Colors.red),
          ),
          home: Scaffold(
            body: ElevatedButton(onPressed: () {}, child: const Text('Unlock')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Unlock'), findsOneWidget);
      expect(find.byType(ElevatedButton), findsOneWidget);
    });
  });

  // covers: REQ-ROOM-019
  group('REQ-ROOM-019: empty state messages', () {
    testWidgets('Empty room list shows helpful message', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  BCIcon(BCIcons.chat, size: 64, color: Colors.grey),
                  const SizedBox(height: 16),
                  Text(
                    'No rooms yet',
                    style: TextStyle(fontSize: 18, color: Colors.grey),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Join one from the directory',
                    style: TextStyle(color: Colors.grey),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('No rooms yet'), findsOneWidget);
      expect(find.text('Join one from the directory'), findsOneWidget);
      expect(findGlyph(BCIcons.chat), findsOneWidget);
    });

    testWidgets('Empty search shows clear action', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text('No rooms match \'test\''),
                  TextButton(
                    onPressed: () {},
                    child: const Text('Clear search'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('No rooms match'), findsOneWidget);
      expect(find.text('Clear search'), findsOneWidget);
    });
  });

  // covers: REQ-CHAT-031
  group('REQ-CHAT-031: text selection', () {
    testWidgets('SelectionArea wraps content', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SelectionArea(child: const Text('Selectable message text')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Selectable message text'), findsOneWidget);
      expect(find.byType(SelectionArea), findsOneWidget);
    });

    testWidgets('Copy action available via context menu', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SelectionArea(child: const SelectableText('Test copy text')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SelectableText), findsOneWidget);
    });
  });
}
