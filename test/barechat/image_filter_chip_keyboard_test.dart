// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-019 (issue #3120): part of the broader "web app can be fully
// operated using only the keyboard" sweep. A prior pass fixed the exact same
// bug (bare `GestureDetector` as the only way to trigger an action — no
// keyboard focus path, despite carrying a screen-reader Semantics label) for
// theme_settings.dart's accent/chat-background swatches (see
// test/barechat/theme_settings_keyboard_test.dart) and flagged
// image_filter_editor.dart's filter-preset chips as "an exact repeat of the
// original swatch bug" still outstanding. This pass fixes that repeat the
// same way: `_filterChip` (lib/barechat/ui/image_filter_editor.dart) now
// wraps its `InkWell` in `Material` instead of a bare `GestureDetector`, and
// adds a `Semantics(button: true, label: ...)` wrapper.
//
// Unlike theme_settings.dart's swatches, `_filterChip` isn't behind Dart
// privacy in a way that blocks testing the real widget — `BCImageFilterEditor`
// is public, so this drives the actual, unmodified production widget
// end-to-end rather than a reproduction harness.

import 'package:barechat/barechat/ui/image_filter_editor.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/semantics.dart';

// Smallest valid 1x1 transparent PNG (same fixture image_editor_test.dart
// uses), so Image.memory decodes without erroring in the test harness.
final Uint8List _tinyPng = Uint8List.fromList(<int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  bool primaryFocusIsWithin(Finder subtreeRoot) {
    final primaryContext = FocusManager.instance.primaryFocus?.context;
    if (primaryContext == null) return false;
    return find
        .descendant(
          of: subtreeRoot,
          matching: find.byElementPredicate((e) => e == primaryContext),
        )
        .evaluate()
        .isNotEmpty;
  }

  Future<bool> tabUntilFocusedWithin(
    WidgetTester tester,
    Finder subtreeRoot, {
    int maxTabs = 20,
  }) async {
    for (var i = 0; i < maxTabs; i++) {
      if (primaryFocusIsWithin(subtreeRoot)) return true;
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    return primaryFocusIsWithin(subtreeRoot);
  }

  testWidgets('REQ-THEME-019: a filter-preset chip is reachable via Tab and '
      'activatable via Enter — not just tappable with a mouse', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCImageFilterEditor(bytes: _tinyPng, filename: 'photo.jpg'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    final sepiaChip = find.bySemanticsLabel('Sepia filter');
    expect(sepiaChip, findsOneWidget);

    final reached = await tabUntilFocusedWithin(tester, sepiaChip);
    expect(
      reached,
      isTrue,
      reason:
          'keyboard Tab traversal must be able to reach the Sepia '
          'filter chip — a GestureDetector-based chip would never accept '
          'focus, so this would fail before the fix',
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    // Selecting a chip re-renders it with `selected: true` in its own
    // Semantics node — the label text itself doesn't change, so re-finding
    // by the same label and checking the underlying Semantics data is what
    // proves activation actually happened (a plain findsOneWidget would
    // pass even if Enter had done nothing).
    final data = tester.getSemantics(sepiaChip);
    expect(
      data.hasSemanticsFlag(SemanticsFlag.isSelected),
      isTrue,
      reason:
          'pressing Enter on the focused chip must select it, same '
          'as a mouse tap would',
    );
  });

  testWidgets('REQ-THEME-019: a filter-preset chip is reachable via Tab and '
      'activatable via Space', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCImageFilterEditor(bytes: _tinyPng, filename: 'photo.jpg'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    final brightChip = find.bySemanticsLabel('Bright filter');
    expect(brightChip, findsOneWidget);

    final reached = await tabUntilFocusedWithin(tester, brightChip);
    expect(
      reached,
      isTrue,
      reason:
          'keyboard Tab traversal must be able to reach the Bright '
          'filter chip',
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();

    final data = tester.getSemantics(brightChip);
    expect(
      data.hasSemanticsFlag(SemanticsFlag.isSelected),
      isTrue,
      reason:
          'pressing Space on the focused chip must select it, same '
          'as a mouse tap would',
    );
  });

  testWidgets('REQ-THEME-019: every filter chip exposes a screen-reader '
      'Semantics(button: true, label: ...) after switching to InkWell', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCImageFilterEditor(bytes: _tinyPng, filename: 'photo.jpg'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    for (final label in [
      'None filter',
      'B&W filter',
      'Sepia filter',
      'Bright filter',
    ]) {
      final finder = find.bySemanticsLabel(label);
      expect(finder, findsOneWidget, reason: label);
      expect(
        tester.getSemantics(finder).hasSemanticsFlag(SemanticsFlag.isButton),
        isTrue,
        reason: label,
      );
    }
  });
}
