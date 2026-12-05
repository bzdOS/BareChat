// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The composer must leave edit/reply mode the moment the send is handed to the
// backend, not when the backend confirms: sendEdit is a polled core job that
// can take minutes, and until it resolved the next typed text used to be sent
// as ANOTHER edit of the same message, silently overwriting it.
import 'dart:async';
import 'dart:convert';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeBackend implements MatrixBackend {
  /// Recorded backend calls, in order: `edit:ID:TEXT`, `msg:BODY`,
  /// `reply:ID:TEXT`.
  final List<String> calls = [];
  Completer<String?>? editGate;
  Completer<String?>? replyGate;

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
  }) {
    calls.add('edit:$editEventId:$newText');
    return editGate!.future;
  }

  @override
  Future<String?> sendReply(
    String roomId,
    String replyToEventId,
    String text, {
    String? mentionsJson,
  }) {
    calls.add('reply:$replyToEventId:$text');
    return replyGate!.future;
  }

  @override
  Future<String?> sendMessage(String roomId, String body, {String? sendToken}) async {
    calls.add('msg:${(jsonDecode(body) as Map)['body']}');
    return 'evt-new';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCEvent _target() =>
    BCEvent('\$orig', senderId: '@me:localhost', body: 'alpha', messageType: 'm.text');

void main() {
  const roomId = '!edit:s.org';
  late _FakeBackend backend;
  late ChatController ctrl;

  setUp(() {
    backend = _FakeBackend();
    BareChatBackend.injectTestBackend(backend);
    ctrl = ChatController(roomId, BareChatBackend());
  });
  tearDown(() {
    ctrl.dispose();
    BareChatBackend.resetBackend();
  });

  test('edit mode is cleared before the edit is confirmed; next text is a new message', () async {
    backend.editGate = Completer<String?>();
    final t = _target();
    ctrl.events.insert(0, t);
    ctrl.startEdit(t);

    final pending = ctrl.sendText('alpha EDITED');
    await Future<void>.delayed(Duration.zero);
    expect(backend.calls, ['edit:\$orig:alpha EDITED']);
    expect(ctrl.editing, isNull, reason: 'cleared while the edit await is pending');

    await ctrl.sendText('y');
    expect(backend.calls, ['edit:\$orig:alpha EDITED', 'msg:y'],
        reason: 'second text is a new message, not a second sendEdit');

    backend.editGate!.complete('evt-edit');
    await pending;
    expect(ctrl.editing, isNull);
    expect(ctrl.composerSendError, isNull);
  });

  test('a sync replacing the original during the edit leaves one event, in place, carrying the edit', () async {
    backend.editGate = Completer<String?>();
    final t = _target();
    final newer = BCEvent('\$newer', senderId: '@x:s.org', body: 'later', messageType: 'm.text');
    ctrl.events.addAll([newer, t]);
    ctrl.startEdit(t);

    final pending = ctrl.sendText('alpha EDITED');
    await Future<void>.delayed(Duration.zero);
    // Simulate sync: a new instance with the same id replaces the original.
    ctrl.events[1] = BCEvent('\$orig',
        senderId: '@me:localhost', body: 'alpha EDITED', messageType: 'm.text',
        content: {'m.relates_to': {'rel_type': 'm.replace', 'event_id': '\$orig'}});
    backend.editGate!.complete('evt-edit');
    await pending;

    final same = ctrl.events.where((e) => e.id == '\$orig').toList();
    expect(same, hasLength(1));
    expect(same.single.body, 'alpha EDITED');
    expect(same.single.isEdited, isTrue);
    expect(ctrl.events.indexOf(same.single), 1, reason: 'stays in place, not index 0');
  });

  test('a failed edit surfaces the error and restores edit mode', () async {
    backend.editGate = Completer<String?>();
    final t = _target();
    ctrl.events.insert(0, t);
    ctrl.startEdit(t);

    final pending = ctrl.sendText('alpha EDITED');
    await Future<void>.delayed(Duration.zero);
    expect(ctrl.editing, isNull);
    backend.editGate!.completeError(Exception('boom'));
    await pending;

    expect(ctrl.composerSendError, isNotNull);
    expect(ctrl.editing, same(t));
  });

  test('a failed edit does not clobber a newer reply started meanwhile', () async {
    backend.editGate = Completer<String?>();
    final t = _target();
    final other = BCEvent('\$other', senderId: '@x:s.org', body: 'hi', messageType: 'm.text');
    ctrl.startEdit(t);
    final pending = ctrl.sendText('alpha EDITED');
    await Future<void>.delayed(Duration.zero);
    ctrl.startReply(other);
    backend.editGate!.completeError(Exception('boom'));
    await pending;

    expect(ctrl.composerSendError, isNotNull);
    expect(ctrl.editing, isNull);
    expect(ctrl.replyTo, same(other));
  });

  test('reply mode is cleared before the reply is confirmed', () async {
    backend.replyGate = Completer<String?>();
    final other = BCEvent('\$other', senderId: '@x:s.org', body: 'hi', messageType: 'm.text');
    ctrl.startReply(other);

    final pending = ctrl.sendText('answer');
    await Future<void>.delayed(Duration.zero);
    expect(ctrl.replyTo, isNull);

    await ctrl.sendText('y');
    expect(backend.calls, ['reply:\$other:answer', 'msg:y']);

    backend.replyGate!.complete('evt-reply');
    await pending;
    expect(ctrl.replyTo, isNull);
  });

  test('a failed reply surfaces the error and restores reply mode', () async {
    backend.replyGate = Completer<String?>();
    final other = BCEvent('\$other', senderId: '@x:s.org', body: 'hi', messageType: 'm.text');
    ctrl.startReply(other);
    final pending = ctrl.sendText('answer');
    await Future<void>.delayed(Duration.zero);
    backend.replyGate!.completeError(Exception('boom'));
    await pending;

    expect(ctrl.composerSendError, isNotNull);
    expect(ctrl.replyTo, same(other));
  });
}
