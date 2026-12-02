// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_disambiguation.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/widgets/chat_list_item.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

BCRoom _room(String id, String name, {String? alias, String? topic}) =>
    BCRoom(id, name: name, canonicalAlias: alias, topic: topic);

void main() {
  group('roomDisambiguators', () {
    test('a name nobody else carries gets no tag', () {
      final tags = roomDisambiguators([
        _room('!a1111:s', 'Alpha'),
        _room('!b2222:s', 'Beta'),
      ]);
      expect(tags, isEmpty);
    });

    test('rooms sharing a name are told apart by alias, server part dropped', () {
      final tags = roomDisambiguators([
        _room('!a:s', 'hubd project journal', alias: '#hub-alpha:hubd'),
        _room('!b:s', 'hubd project journal', alias: '#hub-beta:hubd'),
        _room('!c:s', 'Other'),
      ]);
      expect(tags, {'!a:s': '#hub-alpha', '!b:s': '#hub-beta'});
    });

    test('without an alias the tag is the shortest id prefix that is unique', () {
      final tags = roomDisambiguators([
        _room('!AbCdEfGh:s', 'Journal'),
        _room('!AbCdEfXY:s', 'Journal'),
        _room('!QwErTyUi:s', 'Journal'),
      ]);
      // The first five characters are shared by the first two ids: both are
      // taken out to the first character that differs, and the third needs
      // no more than the others got (one length for the whole group).
      expect(tags['!AbCdEfGh:s'], '!AbCdEfG');
      expect(tags['!AbCdEfXY:s'], '!AbCdEfX');
      expect(tags['!QwErTyUi:s'], '!QwErTyU');
      expect(tags.values.toSet(), hasLength(3));
    });

    test('an id somebody chose is shown whole, not cut mid-word', () {
      final tags = roomDisambiguators([
        _room('!hub-barechat:hubd', 'hubd project journal'),
        _room('!hub-barechat-android:hubd', 'hubd project journal'),
        _room('!hub-fleet-infra:hubd', 'hubd project journal'),
      ]);
      expect(tags, {
        '!hub-barechat:hubd': '!hub-barechat',
        '!hub-barechat-android:hubd': '!hub-barechat-android',
        '!hub-fleet-infra:hubd': '!hub-fleet-infra',
      });
    });

    test('chosen and generated ids in one group each keep their own form', () {
      final tags = roomDisambiguators([
        _room('!hub-mrgd:hubd', 'Journal'),
        _room('!AbCdEfGhIj:s', 'Journal'),
        _room('!ZyXwVuTsRq:s', 'Journal'),
      ]);
      expect(tags['!hub-mrgd:hubd'], '!hub-mrgd');
      expect(tags['!AbCdEfGhIj:s'], '!AbCdE');
      expect(tags['!ZyXwVuTsRq:s'], '!ZyXwV');
    });

    test('ids that differ early stay short, never below the minimum', () {
      final tags = roomDisambiguators([
        _room('!AbCdEfGhIj:s', 'Journal'),
        _room('!ZyXwVuTsRq:s', 'Journal'),
      ]);
      expect(tags['!AbCdEfGhIj:s'], '!AbCdE');
      expect(tags['!ZyXwVuTsRq:s'], '!ZyXwV');
    });

    test('names are compared ignoring case and repeated spaces', () {
      final tags = roomDisambiguators([
        _room('!a1111:s', 'Hub  Journal'),
        _room('!b2222:s', ' hub journal '),
      ]);
      expect(tags.keys.toSet(), {'!a1111:s', '!b2222:s'});
    });

    test('an alias two same-named rooms share falls back to the id for both', () {
      final tags = roomDisambiguators([
        _room('!a1111:s', 'Journal', alias: '#j:s'),
        _room('!b2222:s', 'Journal', alias: '#j:other'),
        _room('!c3333:s', 'Journal', alias: '#own:s'),
      ]);
      expect(tags['!c3333:s'], '#own');
      expect(tags['!a1111:s'], startsWith('!'));
      expect(tags['!b2222:s'], startsWith('!'));
      expect(tags['!a1111:s'], isNot(tags['!b2222:s']));
    });

    test('a hundred same-named rooms all get different tags', () {
      final rooms = [
        for (var i = 0; i < 100; i++)
          _room('!room-number-${i.toString().padLeft(3, '0')}:s', 'hubd project journal'),
      ];
      final tags = roomDisambiguators(rooms);
      expect(tags, hasLength(100));
      expect(tags.values.toSet(), hasLength(100));
    });
  });

  group('chat list row', () {
    // The mock backend, not BareChatBackend().init(): the row only reads the
    // user id and the media resolver, and the real init needs the native core.
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      BareChatBackend.enableTestMode();
      BareChatBackend.injectTestBackend(MockMatrixBackend());
    });
    tearDown(() {
      BareChatBackend.resetBackend();
      BareChatBackend.disableTestMode();
    });

    Future<void> show(WidgetTester tester, BCRoom room, {String? tag}) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: BCChatListItem(room: room, onTap: () {}, disambiguator: tag),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('the tag is shown next to the name and read with it', (tester) async {
      final handle = tester.ensureSemantics();
      await show(tester, _room('!a:s', 'Journal'), tag: '#hub-alpha');
      expect(find.text('#hub-alpha'), findsOneWidget);
      final label = tester
          .getSemantics(find.bySemanticsIdentifier(ChatlistIds.roomRow))
          .label;
      // Read once, together with the name: the row's own label carries the
      // tag, and the visible tag text is left out of the tree.
      expect(label, contains('Journal, #hub-alpha'));
      expect('#hub-alpha'.allMatches(label), hasLength(1), reason: label);
      handle.dispose();
    });

    testWidgets('no tag, no extra element', (tester) async {
      await show(tester, _room('!a:s', 'Journal'));
      expect(
        find.byKey(ChatlistKeys.chatListItemDisambiguator),
        findsNothing,
      );
    });

    testWidgets('a room nobody has written in does not show its topic as a message',
        (tester) async {
      await show(
        tester,
        _room('!q:s', 'queue', topic: "hubd queue 'q' — bridged from queues/q.*.queue.md"),
      );
      expect(find.textContaining('bridged from'), findsNothing);
    });
  });
}
