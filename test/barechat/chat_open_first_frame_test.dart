// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Opening a room builds the rows near the screen first and the rows of the
// wide cache around it a frame later.
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:flutter_test/flutter_test.dart';

import 'b3_chat_view_harness.dart';

const _messages = 60;

class _Backend extends B3ChatBackend {
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult([
    for (var i = 0; i < _messages; i++)
      BCEvent(
        '\$m$i',
        senderId: '@bob:localhost',
        senderName: 'Bob',
        body: 'hello $i',
        messageType: 'm.text',
        eventType: 'm.room.message',
        originServerTs: 1700000000000 - i * 60000,
      ),
  ], end: '');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a room opens with the near rows, the far ones follow', (
    tester,
  ) async {
    final rows = find.byType(BCMessageBubble, skipOffstage: false);
    await pumpB3ChatView(tester, _Backend(), frames: 0);
    var first = 0;
    for (var i = 0; i < 100 && first == 0; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      first = tester.widgetList(rows).length;
    }
    await tester.pump();
    final then = tester.widgetList(rows).length;
    // ignore: avoid_print
    print('ROWS first frame $first, next $then');
    expect(first, greaterThan(0));
    expect(then, greaterThan(first));
  });
}
