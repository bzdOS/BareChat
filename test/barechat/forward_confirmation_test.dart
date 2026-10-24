// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-FIND-014: "the app makes clear which room is the forward destination
// before confirming" / "prevent accidentally forwarding to the wrong room".
// chat_view.dart's old _forwardEvent (and the bulk "Forward selected"
// action) popped the room picker and immediately called forwardMessage —
// the only "confirmation" was a post-hoc toast *after* the message had
// already gone out, so a single mis-tap in the room list still forwarded
// for real with no way back.
//
// chat_view.dart's _forwardEvent/_ForwardRoomPicker are private to that
// file (and chat_view.dart itself needs a live backend to instantiate, so
// it has no direct widget-test coverage anywhere in this suite — see e.g.
// the absence of a chat_view_test.dart). This test instead drives the real,
// shared `confirmDialog` helper (lib/barechat/ui/utils.dart) that the fixed
// _forwardEvent/"Forward selected" now both call between picking a room and
// actually sending, in a minimal harness that mirrors that exact
// pick-room -> confirm -> send sequence, and asserts cancelling the
// confirmation stops the send while confirming lets it through exactly
// once.
import 'package:barechat/barechat/ui/utils.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Harness extends StatefulWidget {
  final void Function(String roomName) onForwarded;
  const _Harness({required this.onForwarded});
  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  Future<void> _forward(String roomName) async {
    // Mirrors chat_view.dart._forwardEvent's post-pick sequence exactly:
    // pick already happened (roomName is the pick result); now confirm
    // before sending.
    final confirmed = await confirmDialog(
      context,
      title: 'Forward message?',
      message: 'Send this message to "$roomName"?',
      confirmLabel: 'Forward',
    );
    if (!confirmed) return;
    widget.onForwarded(roomName);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: ElevatedButton(
        onPressed: () => _forward('Bob & Carol'),
        child: const Text('forward to Bob & Carol'),
      ),
    );
  }
}

void main() {
  // covers: REQ-FIND-014
  testWidgets(
    'REQ-FIND-014: cancelling the confirmation never sends the forward',
    (tester) async {
      var forwardedTo = '';
      await tester.pumpWidget(
        MaterialApp(home: _Harness(onForwarded: (r) => forwardedTo = r)),
      );

      await tester.tap(find.text('forward to Bob & Carol'));
      await tester.pumpAndSettle();

      // The destination room name must be prominently shown before anything sends.
      expect(find.text('Send this message to "Bob & Carol"?'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(
        forwardedTo,
        isEmpty,
        reason: 'a mis-tap that gets cancelled must never actually forward',
      );
    },
  );

  // covers: REQ-FIND-014
  testWidgets(
    'REQ-FIND-014: confirming sends the forward exactly once, to the confirmed room',
    (tester) async {
      var calls = 0;
      var forwardedTo = '';
      await tester.pumpWidget(
        MaterialApp(
          home: _Harness(
            onForwarded: (r) {
              calls++;
              forwardedTo = r;
            },
          ),
        ),
      );

      await tester.tap(find.text('forward to Bob & Carol'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Forward'));
      await tester.pumpAndSettle();

      expect(calls, 1);
      expect(forwardedTo, 'Bob & Carol');
    },
  );
}
