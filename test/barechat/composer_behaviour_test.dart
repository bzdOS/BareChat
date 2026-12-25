// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// What the composer does that no control on its row shows: the paste
// keystroke, the caption hint, the self-destruct entry, and the size of what a
// thumb has to hit on a phone.

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';

import 'support/finders.g.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

Future<void> _pump(WidgetTester tester, Widget child) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Scaffold(body: Column(children: [const Spacer(), child])),
    ),
  );
  await tester.pumpAndSettle();
}

Widget _bar({
  TextEditingController? controller,
  FocusNode? focusNode,
  VoidCallback? onPasteImage,
  VoidCallback? onVoice,
  bool captionable = false,
  bool attached = false,
  Duration? timer,
  ValueChanged<Duration?>? onTimer,
}) => BCInputBar(
  controller: controller ?? TextEditingController(),
  focusNode: focusNode ?? FocusNode(),
  onSend: () {},
  onPickMedia: () {},
  onPasteImage: onPasteImage,
  onVoice: onVoice,
  captionableAttachment: captionable,
  hasPendingAttachment: attached,
  selfDestructTimer: timer,
  onSelfDestructTimerChanged: onTimer,
);

String? _hint(WidgetTester tester) => tester
    .widget<TextField>(
      find.descendant(
        of: ChatFinders.chatComposerFieldByKey,
        matching: find.byType(TextField),
        matchRoot: true,
      ),
    )
    .decoration!
    .hintText;

Future<void> _openFormatting(WidgetTester tester) async {
  await tester.tap(ChatFinders.chatComposerFormatting);
  await tester.pumpAndSettle();
}

void main() {
  final en = L10nEn();

  testWidgets('Ctrl+V pastes an image and leaves the keystroke to the field', (
    tester,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => call.method == 'Clipboard.getData'
          ? <String, Object?>{'text': 'from the clipboard'}
          : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    var pasted = 0;
    final controller = TextEditingController();
    final focusNode = FocusNode();
    await _pump(
      tester,
      _bar(
        controller: controller,
        focusNode: focusNode,
        onPasteImage: () => pasted++,
      ),
    );
    focusNode.requestFocus();
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(pasted, 1);
    expect(controller.text, 'from the clipboard');
  });

  testWidgets(
    'one staged image asks for a caption, a batch of files does not',
    (tester) async {
      await _pump(tester, _bar(captionable: true, attached: true));
      expect(_hint(tester), en.chatInputAddCaptionHint);
      await _pump(tester, _bar(attached: true));
      expect(_hint(tester), isNot(en.chatInputAddCaptionHint));
    },
  );

  testWidgets('the self-destruct entry is there where something takes the '
      'timer, and only there', (tester) async {
    await _pump(tester, _bar(onTimer: (_) {}));
    await _openFormatting(tester);
    expect(ChatFinders.composerSelfDestruct, findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    await _pump(tester, _bar());
    await _openFormatting(tester);
    expect(ChatFinders.composerSelfDestruct, findsNothing);
  });

  testWidgets('"Off" disarms the timer, closing the sheet leaves it', (
    tester,
  ) async {
    final chosen = <Duration?>[];
    await _pump(
      tester,
      _bar(timer: const Duration(minutes: 5), onTimer: chosen.add),
    );
    Future<void> openSheet() async {
      await _openFormatting(tester);
      await tester.tap(ChatFinders.composerSelfDestruct);
      await tester.pumpAndSettle();
    }

    await openSheet();
    expect(ChatFinders.selfDestructOff, findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(ChatFinders.selfDestructOff, findsNothing);
    expect(chosen, isEmpty);

    await openSheet();
    await tester.tap(ChatFinders.selfDestructOff);
    await tester.pumpAndSettle();
    expect(chosen, [null]);
  });

  // REQ-PLAT-039, on a phone.
  testWidgets('what is tapped around the field is 48dp or more', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final sizes = <String, Size>{};

    await _pump(
      tester,
      BCPendingAttachmentBar(
        bytes: _png,
        filename: 'photo.png',
        onCancel: () {},
        onEdit: () {},
      ),
    );
    sizes['attachment edit'] = tester.getSize(ChatFinders.attachmentEdit);
    sizes['attachment remove'] = tester.getSize(ChatFinders.attachmentRemove);

    await _pump(
      tester,
      BCReplyBar(
        event: BCEvent(
          'e',
          senderId: '@bob:x',
          body: 'hi',
          messageType: 'm.text',
          eventType: 'm.room.message',
          originServerTs: 0,
        ),
        onCancel: () {},
        label: 'Replying to',
      ),
    );
    sizes['reply cancel'] = tester.getSize(ChatFinders.replyCancel);

    await _pump(tester, _bar(onVoice: () {}));
    sizes['microphone'] = tester.getSize(ChatFinders.chatSendButton);
    await _pump(tester, _bar(controller: TextEditingController(text: 'x')));
    sizes['send'] = tester.getSize(ChatFinders.chatSendButton);

    await _pump(tester, _bar(onTimer: (_) {}));
    await _openFormatting(tester);
    final items = find.byWidgetPredicate((w) => w is PopupMenuItem);
    expect(items, findsWidgets);
    for (var i = 0; i < items.evaluate().length; i++) {
      sizes['formatting item $i'] = tester.getSize(items.at(i));
    }
    debugDefaultTargetPlatformOverride = null;

    expect({
      for (final e in sizes.entries)
        if (e.value.width < 48 || e.value.height < 48) e.key: e.value,
    }, isEmpty);
  });
}
