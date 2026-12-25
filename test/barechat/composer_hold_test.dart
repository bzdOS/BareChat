// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The microphone held records until let go; a short press starts and stops.

import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/finders.g.dart';

void main() {
  Future<List<String>> bar(WidgetTester tester) async {
    final done = <String>[];
    final controller = TextEditingController();
    final focus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focus.dispose);
    var recording = false;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => BCInputBar(
              controller: controller,
              focusNode: focus,
              onSend: () {},
              onPickMedia: () {},
              onEmoji: () {},
              isRecording: recording,
              onVoice: () {
                done.add(recording ? 'stop' : 'start');
                setState(() => recording = !recording);
              },
              onVoiceHoldEnd: () {
                done.add('let go');
                setState(() => recording = false);
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return done;
  }

  testWidgets('held it records, let go it stops', (tester) async {
    final done = await bar(tester);
    final press = await tester.startGesture(
      tester.getCenter(ChatFinders.chatSendButtonByKey),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(done, ['start']);
    await press.up();
    await tester.pump();
    expect(done, ['start', 'let go']);
  });

  testWidgets('a short press starts, the next one stops', (tester) async {
    final done = await bar(tester);
    await tester.tap(ChatFinders.chatSendButtonByKey);
    await tester.pump();
    expect(done, ['start']);
    await tester.tap(ChatFinders.chatSendButtonByKey);
    await tester.pump();
    expect(done, ['start', 'stop']);
  });
}
