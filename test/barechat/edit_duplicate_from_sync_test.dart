// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Reproduction of the "two bubbles after an edit" defect, built from the live
// dump: a server-style m.replace event arriving in a sync tick next to its
// original, and the sender's own local echo produced by sendText's edit branch.
// Before the fix both leave TWO timeline elements carrying the edited body;
// the timeline must hold one — the original, updated in place.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';

/// Exact pair from the step-1 dump (plain room, events-dump.json): the
/// server-held message and the m.replace event that followed it.
const _originalId = r'$7kzxWo7_QPov-bMEnAzA5xyPTJCRQ6htfUBezYwjpiE';
const _editId = r'$0h_U33rTm_jwFDCYK-w6p783tgXCriYf2sTFm9FmsTE';
const _sender = '@d1139a1794754783802:localhost';

BCEvent _original() => BCEvent(
  _originalId,
  senderId: _sender,
  body: 'diag-1139 original',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1763222400000,
  content: {'body': 'diag-1139 original', 'msgtype': 'm.text'},
);

BCEvent _editEvent() => BCEvent(
  _editId,
  senderId: _sender,
  body: 'diag-1139 original EDITED',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1763222405000,
  content: {
    'body': 'diag-1139 original EDITED',
    'msgtype': 'm.text',
    'm.new_content': {'body': 'diag-1139 original EDITED', 'msgtype': 'm.text'},
    'm.relates_to': {'rel_type': 'm.replace', 'event_id': _originalId},
  },
);

class _EditBackend implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';

  @override
  Future<String?> sendEdit(
    String roomId,
    String editEventId,
    String newText, {
    String msgtype = 'm.text',
    String? mentionsJson,
    String? originalContentJson,
  }) async => r'$edit-sent';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('an edit from sync updates its original in place', () {
    test('the exact dumped pair collapses into one edited bubble', () {
      final merged = mergeIncomingEvents([_original()], [_editEvent()]);

      expect(
        merged.length,
        1,
        reason:
            'the m.replace event is not a message and must not be appended '
            'next to its original',
      );
      final only = merged.single;
      expect(only.id, _originalId, reason: 'the original keeps its id/place');
      expect(only.body, 'diag-1139 original EDITED');
      expect(only.eventType, 'm.room.message');
      expect(only.isEdited, isTrue);
      expect(merged.any((e) => e.id == _editId), isFalse);
    });

    test('the same pair in a cold-load page (newest-first) collapses too', () {
      final loaded = applyEdits([_editEvent(), _original()]);

      expect(loaded.length, 1);
      expect(loaded.single.id, _originalId);
      expect(loaded.single.body, 'diag-1139 original EDITED');
      expect(loaded.single.isEdited, isTrue);
    });
  });

  group('applyEdits edge cases', () {
    BCEvent edit(
      String id,
      int ts,
      String body, {
      String sender = _sender,
      Map<String, dynamic>? extra,
    }) => BCEvent(
      id,
      senderId: sender,
      body: body,
      messageType: 'm.text',
      eventType: 'm.room.message',
      originServerTs: ts,
      content: {
        'body': body,
        'msgtype': 'm.text',
        'm.new_content': {'body': body, 'msgtype': 'm.text', ...?extra},
        'm.relates_to': {'rel_type': 'm.replace', 'event_id': _originalId},
      },
    );

    test('the newest of two edits wins', () {
      final out = applyEdits([
        edit(r'\$e2', 20, 'second'),
        edit(r'\$e1', 10, 'first'),
        _original(),
      ]);
      expect(out.single.body, 'second');
    });

    test('an edit from another sender is ignored', () {
      final out = applyEdits([
        edit(r'\$e1', 10, 'hijack', sender: '@evil:localhost'),
        _original(),
      ]);
      expect(out.length, 1);
      expect(out.single.body, 'diag-1139 original');
      expect(out.single.isEdited, isFalse);
    });

    test('editing html into plain text clears the formatted body', () {
      final html = BCEvent(
        _originalId,
        senderId: _sender,
        body: 'old',
        formattedBody: '<b>old</b>',
        messageType: 'm.text',
        eventType: 'm.room.message',
        originServerTs: 1,
        content: {'body': 'old', 'msgtype': 'm.text'},
      );
      final out = applyEdits([edit(r'\$e1', 10, 'plain'), html]);
      expect(out.single.body, 'plain');
      expect(out.single.formattedBody, isNull);
    });
  });

  group('the sender\'s local echo of an edit', () {
    test(
      'stays the original message, not a self-replace with a null type',
      () async {
        final backend = _EditBackend();
        BareChatBackend.injectTestBackend(backend);
        final ctrl = ChatController('!edit:s.org', BareChatBackend());
        addTearDown(() {
          ctrl.dispose();
          BareChatBackend.resetBackend();
        });

        ctrl.events = [_original()];
        ctrl.editing = ctrl.events.first;
        await ctrl.sendText('diag-1139 original EDITED');

        expect(
          ctrl.events.length,
          1,
          reason: 'the edit is not a second message',
        );
        final echo = ctrl.events.single;
        expect(echo.id, _originalId);
        expect(echo.body, 'diag-1139 original EDITED');
        expect(echo.eventType, 'm.room.message');
        expect(echo.isEdited, isTrue);
        final relatesTo = echo.content?['m.relates_to'];
        expect(
          relatesTo is Map && relatesTo['rel_type'] == 'm.replace',
          isFalse,
          reason:
              'the original must not be rewritten as a replacement of itself',
        );
      },
    );
  });
}
