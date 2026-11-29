// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// At 400 px in Russian the composer field is wide enough to show its whole
// placeholder, not an ellipsis.
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('400px ru: composer hint is not truncated', (tester) async {
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = TextEditingController();
    final focus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: Column(
            children: [
              const Spacer(),
              BCInputBar(
                controller: controller,
                focusNode: focus,
                onSend: () {},
                onPickMedia: () {},
                onEmoji: () {},
                onVoice: () {},
                onSticker: () {},
                onPasteImage: () {},
                onScheduleSend: () {},
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    final width = tester.getSize(field).width;
    final style = Theme.of(tester.element(field)).textTheme.bodyLarge!;
    final hint = L10n.of(tester.element(field)).chatInputMessageHint;
    final p = TextPainter(
      text: TextSpan(text: hint, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    // 16 px of content padding each side.
    expect(
      width - 32,
      greaterThanOrEqualTo(p.width),
      reason:
          'field ${width}px leaves ${width - 32}px for "$hint" '
          'which needs ${p.width}px',
    );
  });
}
