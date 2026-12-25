// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

Widget _bar({
  required Locale locale,
  VoidCallback? onEmoji,
  VoidCallback? onSticker,
  VoidCallback? onPasteImage,
}) {
  return MaterialApp(
    locale: locale,
    localizationsDelegates: L10n.localizationsDelegates,
    supportedLocales: L10n.supportedLocales,
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: BCInputBar(
          controller: TextEditingController(),
          focusNode: FocusNode(),
          onSend: () {},
          onPickMedia: () {},
          onEmoji: onEmoji,
          onSticker: onSticker,
          onPasteImage: onPasteImage,
        ),
      ),
    ),
  );
}

void main() {
  setUpAll(() {
    // L10n loads deferred on first use; warm it up outside the tests.
  });

  testWidgets('the sticker picker is reachable from the composer UI', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    var stickers = 0;
    var emojis = 0;
    await tester.pumpWidget(
      _bar(
        locale: const Locale('en'),
        onEmoji: () => emojis++,
        onSticker: () => stickers++,
      ),
    );
    await tester.pumpAndSettle();

    // The user taps the emoji/stickers button, then the Stickers entry.
    await tester.tap(findGlyph(BCIcons.smile));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ChatKeys.chatComposerStickerEntry));
    await tester.pumpAndSettle();
    expect(stickers, 1);
    expect(emojis, 0);

    // The emoji entry of the same menu still reaches the emoji picker.
    await tester.tap(findGlyph(BCIcons.smile));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ChatKeys.chatComposerEmojiEntry));
    await tester.pumpAndSettle();
    expect(emojis, 1);
    expect(stickers, 1);
  });

  testWidgets('without onSticker the button opens emoji directly', (
    tester,
  ) async {
    var emojis = 0;
    await tester.pumpWidget(
      _bar(locale: const Locale('en'), onEmoji: () => emojis++),
    );
    await tester.pumpAndSettle();
    await tester.tap(findGlyph(BCIcons.smile));
    await tester.pumpAndSettle();
    expect(emojis, 1);
    expect(
      find.byKey(ChatKeys.chatComposerStickerEntry),
      findsNothing,
    );
  });

  testWidgets('the paste-image context menu item uses the l10n key text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _bar(locale: const Locale('en'), onPasteImage: () {}),
    );
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    final g = await tester.startGesture(
      tester.getCenter(find.byType(TextField)),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await g.up();
    await tester.pumpAndSettle();
    // Exact text of chatInputPasteImageTooltip; the old hardcoded literal
    // was just 'Paste image' (find.text matches whole strings).
    expect(find.text('Paste image from clipboard'), findsOneWidget);
    expect(find.text('Paste image'), findsNothing);
  });
}
