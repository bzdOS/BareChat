// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// "Not sent — tap to retry" does what it says: a press on the words retries,
// with a finger and with a mouse, under the bar the chat puts over a bubble.

import 'dart:ui';

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/finders.g.dart';

void main() {
  for (final (type, body) in [('m.text', 'hi'), ('m.image', 'a.png')]) {
    for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
      testWidgets('a press on the words retries: $type, ${kind.name}', (
        tester,
      ) async {
        SharedPreferences.setMockInitialValues({});
        var retried = 0;
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: Scaffold(
              body: Center(
                child: HoverReactionBar(
                  outgoing: true,
                  onReact: (_) {},
                  onReply: () {},
                  onCopy: () {},
                  child: BCMessageBubble(
                    event: BCEvent(
                      'queued-t1',
                      senderId: '@me:x',
                      body: body,
                      messageType: type,
                      originServerTs: DateTime.now().millisecondsSinceEpoch,
                      status: BCEventStatus.error,
                      canRetry: true,
                    ),
                    roomId: '!r:x',
                    outgoing: true,
                    reactions: const [],
                    onReact: (_) {},
                    onDelete: () {},
                    resolveMxc: (_) => '',
                    onRetry: () => retried++,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final at = tester.getCenter(ChatFinders.messageRetryWordsByKey);
        final pointer = await tester.createGesture(kind: kind);
        if (kind == PointerDeviceKind.mouse) {
          await pointer.addPointer(location: Offset.zero);
          await pointer.moveTo(at);
          await tester.pumpAndSettle();
        }
        await pointer.down(at);
        await pointer.up();
        await tester.pump(const Duration(seconds: 1));
        expect(retried, 1);
      });
    }
  }

  testWidgets('the body of a failed message does not promise a retry', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: Center(
            child: BCMessageBubble(
              event: BCEvent(
                'queued-t1',
                senderId: '@me:x',
                body: 'hi',
                messageType: 'm.text',
                originServerTs: DateTime.now().millisecondsSinceEpoch,
                status: BCEventStatus.error,
                canRetry: true,
              ),
              roomId: '!r:x',
              outgoing: true,
              reactions: const [],
              onReact: (_) {},
              onDelete: () {},
              resolveMxc: (_) => '',
              onRetry: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // A tooltip around the whole bubble would stand above the words too.
    expect(
      find.ancestor(
        of: ChatFinders.messageRetryWordsByKey,
        matching: find.byType(Tooltip),
      ),
      findsNothing,
    );
  });
}
