// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A received m.file bubble must expose the file NAME in the accessibility
// tree (a screen reader / a semantics-only scenario cannot read the pixels),
// on a node that is a button with a tap action (the file opens on tap).
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/semantics.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });

  const name = 'wl-doc-123.pdf';

  testWidgets('received m.file bubble: some button node with a tap action names the file', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final e = BCEvent(
      r'$f1',
      senderId: '@alice:example.org',
      senderName: 'Alice',
      body: name,
      messageType: 'm.file',
      eventType: 'm.room.message',
      originServerTs: DateTime.now().millisecondsSinceEpoch,
      content: const {
        'body': name,
        'msgtype': 'm.file',
        'url': 'https://example.invalid/f.pdf',
        'info': {'size': 329, 'mimetype': 'application/pdf'},
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BCMessageBubble(
            event: e,
            roomId: '!room:example.org',
            outgoing: false,
            canRedactOthers: false,
            reactions: const [],
            resolveMxc: (s) => s,
            isImage: false,
            encrypted: false,
            isPinned: false,
            ogDataList: const [],
            autoLoadImage: false,
            showCaptions: true,
            onReact: (_) {},
            onDelete: () {},
            threadReplyCount: 0,
          ),
        ),
      ),
    );
    await tester.pump();

    final dump = <String>[];
    var named = false;
    var namedButtonWithTap = false;
    void walk(SemanticsNode n) {
      final d = n.getSemanticsData();
      final texts = [d.label, d.value, d.hint, d.tooltip];
      final isButton = d.flagsCollection.isButton;
      final hasTap = d.hasAction(SemanticsAction.tap);
      dump.add(
        'node ${n.id} button=$isButton tap=$hasTap label="${d.label}" '
        'value="${d.value}" hint="${d.hint}" tooltip="${d.tooltip}"',
      );
      if (texts.any((t) => t.contains(name))) {
        named = true;
        if (isButton && hasTap) namedButtonWithTap = true;
      }
      n.visitChildren((c) {
        walk(c);
        return true;
      });
    }

    walk(rootSemanticsNodeOf(tester));
    final all = dump.join('\n');
    expect(named, isTrue, reason: 'no node mentions $name:\n$all');
    expect(
      namedButtonWithTap,
      isTrue,
      reason: 'no button+tap node carries $name:\n$all',
    );
    handle.dispose();
  });
}
