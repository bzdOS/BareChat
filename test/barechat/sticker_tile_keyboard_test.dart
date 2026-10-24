// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-019 (issue #3120): part of the broader "operable by keyboard
// alone, with real screen-reader labels" sweep. A prior static-code audit
// pass fixed the identical bug (bare GestureDetector, no keyboard focus
// path, no Semantics label) for theme_settings.dart's accent/chat-background
// swatches and flagged sticker_manager.dart's grid/list tiles — the recent-
// stickers row, the saved-stickers row, and the room-emoji/imported-sticker
// grid — as repeats of the same bug still outstanding. This pass fixes all
// three the same way: each tile's `GestureDetector` is now `Material` +
// `InkWell` (focusable, Enter/Space-activatable by default, and forwards
// long-press the same way GestureDetector did) wrapped in an outer
// `Semantics(button: true, label: ...)`.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/ui/sticker_manager.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
    int maxTabs = 30,
  }) async {
    for (var i = 0; i < maxTabs; i++) {
      if (primaryFocusIsWithin(subtreeRoot)) return true;
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    return primaryFocusIsWithin(subtreeRoot);
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() async {
    // AppState is a singleton whose in-memory recent/saved sticker lists
    // outlive individual tests in this file — reset so tests don't leak
    // into each other (same pattern app_state_test.dart documents for
    // savedStickers/recentStickers).
    await AppState().clearRecentStickers();
    await AppState().clearSavedStickers();
  });

  // covers: REQ-THEME-019
  testWidgets('REQ-THEME-019: a recent-sticker tile is reachable via Tab, '
      'has a screen-reader label, and sends on Enter', (tester) async {
    await AppState().addRecentSticker('mxc://example.org/one');

    String? sent;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(body: BCStickerManager(onSend: (url) => sent = url)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    // The tile's Image.network has no real network in a widget test —
    // flutter_test's offline HttpClient always answers 400. Consume the
    // resulting NetworkImageLoadException so it doesn't fail this test,
    // exactly as Flutter's own test docs recommend (same pattern
    // test/barechat/user_search_dialog_test.dart already documents for an
    // identical mxc://-avatar scenario) — this test cares about keyboard
    // reachability/activation, not a real image fetch.
    tester.takeException();

    final tile = find.bySemanticsLabel('Send sticker');
    expect(
      tile,
      findsOneWidget,
      reason: 'expected exactly one recent-sticker tile with no stored name',
    );

    final reached = await tabUntilFocusedWithin(tester, tile);
    expect(
      reached,
      isTrue,
      reason:
          'keyboard Tab traversal must be able to reach the recent '
          'sticker tile — a GestureDetector-based tile would never accept '
          'focus, so this would fail before the fix',
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(
      sent,
      'mxc://example.org/one',
      reason:
          'pressing Enter on the focused tile must send it, same as a '
          'mouse tap would',
    );
  });

  // covers: REQ-THEME-019
  testWidgets('REQ-THEME-019: a saved-sticker tile is reachable via Tab and '
      'activatable via Space', (tester) async {
    await AppState().addSavedSticker('mxc://example.org/saved-one');

    String? sent;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(body: BCStickerManager(onSend: (url) => sent = url)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    // See the recent-sticker test above: consume the expected offline-
    // harness NetworkImageLoadException.
    tester.takeException();

    final tile = find.bySemanticsLabel('Send saved sticker');
    expect(tile, findsOneWidget);

    final reached = await tabUntilFocusedWithin(tester, tile);
    expect(
      reached,
      isTrue,
      reason:
          'keyboard Tab traversal must be able to reach the saved '
          'sticker tile',
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();

    expect(
      sent,
      'mxc://example.org/saved-one',
      reason:
          'pressing Space on the focused tile must send it, same as a '
          'mouse tap would',
    );
  });
}
