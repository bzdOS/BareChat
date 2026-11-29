import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';

const _me = '@me:example.org';
const _peer = '@bob:example.org';

BCEvent _msg(String id, String sender, String body, int ts) => BCEvent(
  id,
  senderId: sender,
  messageType: 'm.text',
  eventType: 'm.room.message',
  body: body,
  originServerTs: ts,
  content: {'body': body, 'msgtype': 'm.text'},
);

BCEvent _redaction(String target, String sender) => BCEvent(
  r'$red1',
  senderId: sender,
  eventType: 'm.room.redaction',
  content: {'redacts': target},
);

BCEvent _edit(String id, String target, String sender, String body, int ts) =>
    BCEvent(
      id,
      senderId: sender,
      eventType: 'm.room.message',
      messageType: 'm.text',
      body: '* $body',
      originServerTs: ts,
      content: {
        'body': '* $body',
        'm.new_content': {'body': body, 'msgtype': 'm.text'},
        'm.relates_to': {'rel_type': 'm.replace', 'event_id': target},
      },
    );

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('1 allowErase=false: my own redaction of my message erases', () {
    final out = applyRedactions(
      [_msg(r'$t', _me, 'mine', 5)],
      [_redaction(r'$t', _me)],
      null,
      eraseLocal: false,
      myUserId: _me,
    );
    expect(out.single.redacted, isTrue);
    expect(out.single.body, '');
    expect(out.single.isRemoteDeleted, isFalse);
  });

  test('2 allowErase=false: peer redaction of peer message is kept', () {
    final out = applyRedactions(
      [_msg(r'$t', _peer, 'secret', 5)],
      [_redaction(r'$t', _peer)],
      null,
      eraseLocal: false,
      myUserId: _me,
    );
    expect(out.single.body, 'secret');
    expect(out.single.redacted, isFalse);
    expect(out.single.isRemoteDeleted, isTrue);
  });

  test('3 allowErase=true: peer redaction erases', () {
    final out = applyRedactions(
      [_msg(r'$t', _peer, 'secret', 5)],
      [_redaction(r'$t', _peer)],
      null,
      eraseLocal: true,
      myUserId: _me,
    );
    expect(out.single.redacted, isTrue);
    expect(out.single.body, '');
  });

  test('3b allowErase=false: moderator redaction of my message is kept', () {
    final out = applyRedactions(
      [_msg(r'$t', _me, 'mine', 5)],
      [_redaction(r'$t', _peer)],
      null,
      eraseLocal: false,
      myUserId: _me,
    );
    expect(out.single.body, 'mine');
    expect(out.single.isRemoteDeleted, isTrue);
  });

  test('4 allowErase=false: my own edit replaces without history', () {
    final out = applyEdits(
      [_edit(r'$e', r'$t', _me, 'new', 9), _msg(r'$t', _me, 'old', 5)],
      eraseLocal: false,
      myUserId: _me,
    );
    expect(out.single.body, 'new');
    expect(out.single.editHistory, isEmpty);
  });

  test('5 allowErase=false: peer edit keeps history', () {
    final out = applyEdits(
      [_edit(r'$e', r'$t', _peer, 'new', 9), _msg(r'$t', _peer, 'old', 5)],
      eraseLocal: false,
      myUserId: _me,
    );
    expect(out.single.body, 'new');
    expect(out.single.editHistory.map((h) => h['body']), ['old', 'new']);
  });
}
