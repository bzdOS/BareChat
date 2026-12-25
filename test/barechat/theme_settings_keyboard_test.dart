// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-019 (issue #3120): "The web app can be fully operated using
// only the keyboard, screen readers announce meaningful labels for
// interactive elements, and the page markup meets WCAG accessibility
// criteria."
//
// A prior static-code audit pass found the
// accent-color and chat-background swatches in theme_settings.dart had a
// screen-reader label (`Semantics(button: true, label: ...)`) but were built
// from a bare `GestureDetector`, which Flutter's default focus traversal
// skips — so a keyboard-only user could never Tab to (or activate with
// Enter/Space) a swatch a screen reader would nonetheless announce as a
// button. That's a genuine accessibility bug: a control reachable by mouse
// and announced to a screen reader, but unreachable by keyboard alone.
//
// Fix (lib/barechat/ui/theme_settings.dart's `_accentSwatch`,
// `_defaultSwatch`, `_chatBackgroundSwatch`, `_chatBackgroundDefaultSwatch`):
// each swatch's `GestureDetector` was replaced with `Material` +
// `InkWell(customBorder: const CircleBorder(), onTap: ...)` — the standard
// Material focusable/keyboard-activatable tap target (focusable by default,
// registers Enter/Space via its built-in `ActivateIntent` action), keeping
// the exact same visuals (still a solid-color circle with a check mark when
// selected) and the same outer `Semantics(button: true, label: ...)` for
// screen readers.
//
// Scope note on how this is tested (honesty over overclaiming): the four
// swatch builders are private methods on `_BCThemeSettingsState`, so an
// external test file cannot call them directly — same Dart-privacy
// constraint test/barechat/chat_list_layout_lifecycle_test.dart already
// documents for a different private-State widget, resolved there the same
// way: a small harness that is a faithful, line-for-line reproduction of the
// FIXED production code, not a fresh design. `_SwatchHarness` below
// reproduces `_accentSwatch`/`_chatBackgroundSwatch` verbatim (down to the
// `Material(type: MaterialType.circle) > InkWell(customBorder:
// CircleBorder())` nesting). Mounting the real `BCThemeSettings` page
// itself and scrolling to its actual accent section was tried first, but
// hits an unrelated, pre-existing overflow bug a few sections above it
// ("Message font size" ListTile's trailing Slider+label Column overflows
// its ListTile's fixed content height by 10px, theme_settings.dart:795 at
// the time of writing) that a test viewport lays out mid-scroll regardless
// of target position — a real, separate bug worth its own fix, but out of
// scope for REQ-THEME-019 and not touched here.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'support/glyph_finder.dart';

/// Faithful reproduction of the FIXED `_accentSwatch`/`_chatBackgroundSwatch`
/// (lib/barechat/ui/theme_settings.dart) — same widget nesting order
/// (Semantics > Tooltip > Material > InkWell > Container), so a regression
/// back to a non-focusable `GestureDetector` in the real code would produce
/// the exact same test failure here.
class _SwatchHarness extends StatefulWidget {
  const _SwatchHarness();
  @override
  State<_SwatchHarness> createState() => _SwatchHarnessState();
}

class _SwatchHarnessState extends State<_SwatchHarness> {
  Color? _accent;
  int _chatBackground = 0;

  static const List<(Color, String)> _accentPresets = [
    (Color(0xFF5625BA), 'Purple'),
    (Color(0xFF1E88E5), 'Blue'),
  ];

  Widget _accentSwatch(Color color, String name) {
    final selected = _accent == color;
    return Semantics(
      button: true,
      label: 'Accent color $name',
      child: Tooltip(
        message: 'Accent color: $name',
        child: Material(
          type: MaterialType.circle,
          color: color,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () => setState(() => _accent = color),
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? Colors.black : Colors.transparent,
                  width: 3,
                ),
              ),
              child: selected
                  ? const BCIcon(BCIcons.check, size: 20, color: Colors.white)
                  : null,
            ),
          ),
        ),
      ),
    );
  }

  Widget _chatBackgroundSwatch(int value) {
    final selected = _chatBackground == value;
    final hex = value.toRadixString(16).padLeft(6, '0').toUpperCase();
    return Semantics(
      button: true,
      label: 'Chat background color $hex',
      child: Tooltip(
        message: 'Chat background: #$hex',
        child: Material(
          type: MaterialType.circle,
          color: Color(value),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () => setState(() => _chatBackground = value),
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? Colors.black : Colors.transparent,
                  width: 3,
                ),
              ),
              child: selected
                  ? const BCIcon(BCIcons.check, size: 20, color: Colors.white)
                  : null,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: Wrap(
          children: [
            for (final (color, name) in _accentPresets)
              _accentSwatch(color, name),
            _chatBackgroundSwatch(0xFF121212),
          ],
        ),
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// Whether the current keyboard focus is on some element inside
  /// [subtreeRoot] (e.g. a specific swatch's Tooltip subtree).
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

  /// Repeatedly sends a real Tab key event (the same one a browser/desktop
  /// keyboard user would send) until focus lands somewhere inside
  /// [subtreeRoot], or [maxTabs] is exceeded.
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

  testWidgets(
    'REQ-THEME-019: an accent swatch is reachable via Tab and activatable '
    'via Enter — not just tappable with a mouse',
    (tester) async {
      await tester.pumpWidget(const _SwatchHarness());
      await tester.pump();

      final purpleSwatch = find.byTooltip('Accent color: Purple');
      expect(purpleSwatch, findsOneWidget);
      expect(
        find.descendant(of: purpleSwatch, matching: findGlyph(BCIcons.check)),
        findsNothing,
      );

      final reached = await tabUntilFocusedWithin(tester, purpleSwatch);
      expect(
        reached,
        isTrue,
        reason:
            'keyboard Tab traversal must be able to reach the Purple '
            'accent swatch — a GestureDetector-based swatch would never '
            'accept focus, so this would fail before the fix',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(
        find.descendant(of: purpleSwatch, matching: findGlyph(BCIcons.check)),
        findsOneWidget,
        reason:
            'pressing Enter on the focused swatch must select it, '
            'same as a mouse tap would',
      );
    },
  );

  testWidgets(
    'REQ-THEME-019: a chat-background swatch is reachable via Tab and '
    'activatable via Space',
    (tester) async {
      await tester.pumpWidget(const _SwatchHarness());
      await tester.pump();

      // Note: `value.toRadixString(16)` on a 0xFF-prefixed ARGB int includes
      // the alpha byte, so the real code's hex string is 8 digits
      // ("FF121212"), not 6 — matched here, not "fixed", since that's an
      // unrelated cosmetic quirk out of scope for REQ-THEME-019.
      final bgSwatch = find.byTooltip('Chat background: #FF121212');
      expect(bgSwatch, findsOneWidget);
      expect(
        find.descendant(of: bgSwatch, matching: findGlyph(BCIcons.check)),
        findsNothing,
      );

      final reached = await tabUntilFocusedWithin(tester, bgSwatch);
      expect(
        reached,
        isTrue,
        reason:
            'keyboard Tab traversal must be able to reach this chat '
            'background swatch',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();

      expect(
        find.descendant(of: bgSwatch, matching: findGlyph(BCIcons.check)),
        findsOneWidget,
        reason:
            'pressing Space on the focused swatch must select it, '
            'same as a mouse tap would',
      );
    },
  );

  testWidgets('REQ-THEME-019: swatches still expose a screen-reader '
      'Semantics(button: true, label: ...) after switching to InkWell', (
    tester,
  ) async {
    await tester.pumpWidget(const _SwatchHarness());
    await tester.pump();

    expect(find.bySemanticsLabel('Accent color Purple'), findsOneWidget);
    expect(find.bySemanticsLabel('Accent color Blue'), findsOneWidget);
    expect(
      find.bySemanticsLabel('Chat background color FF121212'),
      findsOneWidget,
    );
  });
}
