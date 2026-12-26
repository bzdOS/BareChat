// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/encryption_boundary.dart';
import 'package:barechat/barechat/features/service_folding.dart';
import 'package:barechat/barechat/ui/widgets/bubble/service_line.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

BCEvent message(String id, {bool? encrypted, int ts = 0}) => BCEvent.fromJson({
  'id': id,
  'sender_id': '@a:s',
  'event_type': 'm.room.message',
  'message_type': 'm.text',
  'body': id,
  'origin_server_ts': ts,
  'was_encrypted': ?encrypted,
});

BCEvent state(
  String id, {
  String type = 'm.room.encryption',
  String? key = '',
  bool replaces = false,
  String by = '@a:s',
}) => BCEvent.fromJson({
  'id': id,
  'sender_id': by,
  'event_type': type,
  'state_key': ?key,
  'replaces_state': replaces,
  'origin_server_ts': 0,
});

/// Newest first, as the timeline is; written here oldest first.
EncryptionBoundary of(List<BCEvent> oldestFirst) =>
    EncryptionBoundary.of(oldestFirst.reversed.toList());

List<bool> before(EncryptionBoundary b, List<String> ids) => [
  for (final id in ids) b.isBefore(message(id)),
];

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
  });

  test('the place in the list counts, not the sender clock', () {
    final b = of([
      message('old', encrypted: false, ts: 9000),
      state('on'),
      message('late', encrypted: false, ts: 1),
    ]);
    expect(before(b, ['old', 'late']), [true, false]);
    expect(b.hasPlainBefore, isTrue);
  });

  test('a repeat does not move the boundary', () {
    for (final marked in [true, false]) {
      final b = of([
        message('old', encrypted: false),
        state('on'),
        message('secret', encrypted: true),
        message('injected', encrypted: false),
        state('again', replaces: marked),
      ]);
      expect(before(b, ['old', 'secret', 'injected']), [true, false, false]);
    }
    // only the repeat is loaded: nothing is known
    final b = of([
      message('secret', encrypted: true),
      message('injected', encrypted: false),
      state('again'),
    ]);
    expect(before(b, ['secret', 'injected']), [false, false]);
    expect(
      before(of([message('x', encrypted: false), state('r', replaces: true)]), [
        'x',
      ]),
      [false],
    );
  });

  test('without the state event nothing is before', () {
    for (final other in [
      state('message of that type', key: null),
      state('other key', key: 'x'),
    ]) {
      final b = of([message('old', encrypted: false), other]);
      expect(before(b, ['old']), [false], reason: other.id);
    }
  });

  test('the line goes where the older neighbour is from before', () {
    final b = of([message('old', encrypted: false), state('on')]);
    expect(b.divides(message('old'), message('on')), isTrue);
    expect(b.divides(message('on'), message('new')), isFalse);
    expect(b.divides(null, message('old')), isFalse);
    // a room encrypted from the start has nothing in clear above
    final born = of([state('create', type: 'm.room.create'), state('on')]);
    expect(born.divides(message('create'), message('on')), isFalse);
  });

  Future<void> pump(WidgetTester tester, BCEvent event, {double? width}) async {
    tester.view.physicalSize = Size(width ?? 800, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCMessageBubble(
            event: event,
            roomId: '!r:s',
            outgoing: true,
            resolveMxc: (url) => url,
            reactions: const [],
            onReact: (_) {},
            onDelete: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder saying(String text) =>
      find.byWidgetPredicate((w) => w is Text && w.data == text);

  testWidgets('every state event is a service line', (tester) async {
    final l10n = L10nEn();
    for (final (type, text) in [
      ('m.room.encryption', l10n.serviceEncryptionEnabled),
      ('m.room.member', l10n.serviceMembershipChanged),
      ('m.room.create', l10n.serviceRoomCreated),
      ('m.room.power_levels', l10n.serviceRoomChanged),
      ('im.example.custom', l10n.serviceRoomChanged),
    ]) {
      await pump(tester, state('s', type: type));
      expect(find.byType(BCServiceLine), findsOneWidget, reason: type);
      expect(saying(text), findsOneWidget, reason: type);
      expect(saying(l10n.chatViewUnsupportedMessageType), findsNothing);
    }
  });

  testWidgets('the unsupported bubble fits a narrow phone', (tester) async {
    await pump(
      tester,
      state('s', type: 'm.unknown.kind', key: null),
      width: 300,
    );
    expect(saying(L10nEn().chatViewUnsupportedMessageType), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the line is centred and fits a narrow phone', (tester) async {
    for (final locale in [const Locale('en'), const Locale('de')]) {
      tester.view.physicalSize = const Size(280, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const Scaffold(body: BCEncryptionDivider()),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final words = find.descendant(
        of: find.byType(BCEncryptionDivider),
        matching: find.byType(Text),
      );
      expect(tester.getCenter(words).dx, moreOrLessEquals(140, epsilon: 0.5));
    }
  });

  List<String> folded(List<BCEvent> oldestFirst) => [
    for (final e in foldServiceEvents(oldestFirst.reversed.toList())) e.id,
  ].reversed.toList();

  List<BCEvent> roomStart() => [
    state('create', type: 'm.room.create'),
    state('join', type: 'm.room.member', key: '@a:s'),
    state('power', type: 'm.room.power_levels'),
    state('rules', type: 'm.room.join_rules'),
    state('history', type: 'm.room.history_visibility'),
    state('guests', type: 'm.room.guest_access'),
    state('enc'),
    state('name', type: 'm.room.name'),
  ];

  test('a room begins with two lines', () {
    expect(folded([...roomStart(), message('hello')]), [
      'create',
      'enc',
      'hello',
    ]);
    // the other side's join is theirs, not part of the creation
    expect(
      folded([
        ...roomStart(),
        state('peer', type: 'm.room.member', key: '@b:s', by: '@b:s'),
      ]),
      ['create', 'enc', 'peer'],
    );
    expect(
      folded([
        state('create', type: 'm.room.create'),
        state('power', type: 'm.room.power_levels'),
      ]),
      ['create'],
    );
  });

  test('neighbours that read the same are one line', () {
    expect(
      folded([
        message('a'),
        state('p', type: 'm.room.power_levels'),
        state('t', type: 'm.room.topic'),
        state('m1', type: 'm.room.member', key: '@b:s'),
        state('m2', type: 'm.room.member', key: '@c:s'),
        state('n', type: 'm.room.name'),
        message('b'),
        state('v', type: 'm.room.avatar'),
        message('c'),
        message('d'),
      ]),
      ['a', 't', 'm2', 'n', 'b', 'v', 'c', 'd'],
    );
  });
}
