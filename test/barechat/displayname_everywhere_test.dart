// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Sender naming priority (local nickname, room-member display name,
// localpart) in the thread list, thread replies, typing label, chat export
// and the invite text.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/thread_view.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

BCEvent _ev(
  String id, {
  String sender = '@ilya:example.org',
  String? name,
  String? root,
  int ts = 0,
}) => BCEvent(
  id,
  senderId: sender,
  senderName: name,
  body: 'body $id',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: ts,
  content: root == null
      ? null
      : {
          'body': 'body $id',
          'msgtype': 'm.text',
          'm.relates_to': {'rel_type': 'm.thread', 'event_id': root},
        },
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });
  const names = {'@ilya:example.org': 'Илья Петров'};
  const id = '@ilya:example.org';

  test('displayNameFor: nickname > display name > localpart', () {
    expect(displayNameFor(id, {id: 'Nick'}, names), 'Nick');
    expect(displayNameFor(id, {}, names), 'Илья Петров');
    expect(displayNameFor(id, {}, {}), 'ilya');
    expect(displayNameFor(id, {}, {id: ''}), 'ilya');
  });

  testWidgets('thread list sheet and thread replies show the display name', (
    t,
  ) async {
    final ctrl = ChatController('!r:example.org', BareChatBackend());
    ctrl.events = [_ev('r1', root: 'root', ts: 2), _ev('root', ts: 1)];
    late BuildContext ctx;
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Builder(
          builder: (c) {
            ctx = c;
            return const Scaffold();
          },
        ),
      ),
    );
    await t.pumpAndSettle();
    showThreadListSheet(
      ctx,
      roomId: '!r:example.org',
      controller: ctrl,
      resolveMxc: (s) => s,
      currentUserId: '@me:example.org',
      memberNames: names,
    );
    await t.pumpAndSettle();
    expect(find.textContaining('Илья Петров'), findsOneWidget);
    expect(find.textContaining('ilya'), findsNothing);
    await t.tap(find.byType(ListTile));
    await t.pumpAndSettle();
    // root + reply bubble headers
    expect(find.text('Илья Петров'), findsWidgets);
    expect(find.text('ilya'), findsNothing);
    await t.pumpWidget(const SizedBox());
    ctrl.dispose();
  });

  testWidgets('typing label uses the display name', (t) async {
    late L10n l10n;
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Builder(
          builder: (c) {
            l10n = L10n.of(c);
            return const SizedBox();
          },
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(typingLabelFor(l10n, [id], {}, names), 'Илья Петров');
    expect(typingLabelFor(l10n, [id], {}, {}), 'ilya');
    expect(
      typingLabelFor(l10n, [id, '@bob:example.org'], {}, names),
      contains('Илья Петров'),
    );
  });

  test('chat export line uses the display name', () {
    expect(chatExportLine('t', _ev('1'), {}, names), '[t] Илья Петров: body 1');
    expect(chatExportLine('t', _ev('1'), {}, {}), '[t] ilya: body 1');
  });

  test('invite text names the inviter by display name', () {
    final room = BCRoom(
      '!i:example.org',
      membership: BCMembership.invite,
      latestEvent: _ev('1', name: 'Илья Петров'),
    );
    expect(inviterLabel(room, {}), 'Илья Петров');
    expect(inviterLabel(room, {id: 'Nick'}), 'Nick');
    final bare = BCRoom(
      '!i:example.org',
      membership: BCMembership.invite,
      latestEvent: _ev('1'),
    );
    expect(inviterLabel(bare, {}), 'ilya');
  });
}
