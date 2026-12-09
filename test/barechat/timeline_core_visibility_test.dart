// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Which timeline events are drawn, and when automatic paging of older history
// stops, is decided by the Rust core (timeline_view.rs). Behaviour test with the
// real core library driving a real ChatController: reactions, thread replies,
// redactions and ignored senders are hidden; the hide-state setting hides member
// joins; search keeps thread replies; the answer is memoised per change.
import 'dart:io';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const soPath = 'native/barechat_core/target/debug/libbarechat_core.so';
  final soAvailable = File(soPath).existsSync();

  BCEvent msg(String id, String body, {String sender = '@bob:x', Map<String, dynamic>? content}) =>
      BCEvent(id, senderId: sender, body: body, messageType: 'm.text', eventType: 'm.room.message', content: content);
  BCEvent reaction(String id) => BCEvent(id, senderId: '@bob:x', eventType: 'm.reaction', content: {
        'm.relates_to': {'rel_type': 'm.annotation', 'event_id': '\$a', 'key': 'x'},
      });
  BCEvent threadReply(String id, String body) => msg(id, body, content: {
        'm.relates_to': {'rel_type': 'm.thread', 'event_id': '\$a'},
      });
  BCEvent redaction(String id) => BCEvent(id, senderId: '@bob:x', eventType: 'm.room.redaction', content: {'redacts': '\$a'});
  BCEvent join(String id) => BCEvent(id, senderId: '@bob:x', body: '', eventType: 'm.room.member', content: {'membership': 'join'});

  late ChatController ctrl;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    ctrl = ChatController('!room:example.org', BareChatBackend());
  });

  List<String> ids() => ctrl.filteredEvents.map((e) => e.id).toList();

  group('core decides what the timeline draws', () {
    test('reactions, thread replies, redactions and ignored senders are hidden', () {
      ctrl.events = [
        msg('\$a', 'hello'),
        reaction('\$r'),
        threadReply('\$t', 'in thread'),
        redaction('\$d'),
        msg('\$i', 'spam', sender: '@ign:x'),
        msg('\$b', 'bye'),
      ];
      ctrl.ignoredUserIds = {'@ign:x'};
      expect(ids(), ['\$a', '\$b']);
    }, skip: !soAvailable);

    test('hideStateEvents hides member joins, and only then', () async {
      ctrl.events = [msg('\$a', 'hello'), join('\$j')];
      expect(ids(), ['\$a', '\$j']);
      await AppState().setBool(SettingKeys.hideStateEvents, true);
      expect(ids(), ['\$a']);
      await AppState().setBool(SettingKeys.hideStateEvents, false);
    }, skip: !soAvailable);

    test('search keeps thread replies and matches the body', () {
      ctrl.events = [msg('\$a', 'hello world'), threadReply('\$t', 'needle in thread'), msg('\$b', 'other')];
      expect(ids(), ['\$a', '\$b']);
      ctrl.searchQuery = 'needle';
      expect(ids(), ['\$t']);
      ctrl.searchQuery = 'HELLO';
      expect(ids(), ['\$a']);
    }, skip: !soAvailable);

    test('a redacted reaction known from another page stays hidden', () {
      ctrl.events = [reaction('\$r'), msg('\$a', 'x')];
      ctrl.events = [BCEvent('\$r', senderId: '@bob:x', eventType: 'm.room.message', redacted: true), msg('\$a', 'x')];
      expect(ids(), ['\$a']);
    }, skip: !soAvailable);
  });

  group('memo', () {
    test('same list object on a repeated read; new one after an events change', () {
      ctrl.events = [msg('\$a', 'one'), reaction('\$r')];
      final first = ctrl.filteredEvents;
      expect(identical(ctrl.filteredEvents, first), isTrue);
      ctrl.events.insert(0, msg('\$b', 'two')); // in-place change
      final second = ctrl.filteredEvents;
      expect(identical(second, first), isFalse);
      expect(second.map((e) => e.id), ['\$b', '\$a']);
      ctrl.events[0] = msg('\$c', 'three'); // in-place replace
      expect(ctrl.filteredEvents.map((e) => e.id), ['\$c', '\$a']);
      ctrl.searchQuery = 'three';
      expect(ctrl.filteredEvents.map((e) => e.id), ['\$c']);
    }, skip: !soAvailable);

    test('timing: 2000 events, first call and repeated call', () async {
      // Cache the two settings (an uncached read scans kSettings; in the app they are cached).
      await AppState().setBool(SettingKeys.hideStateEvents, false);
      await AppState().setBool(SettingKeys.hideAccountEvents, false);
      ctrl.events = [
        for (var i = 0; i < 2000; i++)
          i % 5 == 0 ? reaction('\$r$i') : msg('\$m$i', 'message number $i'),
      ];
      final sw = Stopwatch()..start();
      final first = ctrl.filteredEvents;
      final firstUs = sw.elapsedMicroseconds;
      expect(first.length, 1600);
      sw
        ..reset()
        ..start();
      for (var i = 0; i < 1000; i++) {
        ctrl.filteredEvents;
      }
      final repeatUs = sw.elapsedMicroseconds / 1000;
      // ignore: avoid_print
      print('TIMING 2000 events: first=${firstUs}us repeated=${repeatUs.toStringAsFixed(1)}us/read');
      expect(repeatUs, lessThan(firstUs / 5));
    }, skip: !soAvailable);
  });

  group('auto-paging decision', () {
    Map<String, dynamic> decide(int before, int after, int pages, {bool canScroll = false, bool hasMore = true}) =>
        RustSdkBackend.timelinePageMore({
          'visible_before': before,
          'visible_after': after,
          'pages_without_visible': pages,
          'can_scroll': canScroll,
          'has_more': hasMore,
        });

    test('three pages with nothing visible stop; a visible event resets the budget', () {
      var pages = 0;
      var fetched = 0;
      while (decide(0, 0, pages)['page'] == true) {
        pages++;
        fetched++;
        expect(fetched, lessThan(10));
      }
      expect(fetched, 3);
      expect(decide(0, 0, 3)['stop'], 'no_visible');
      // a new visible event: pages again
      expect(decide(0, 1, 3)['page'], true);
      expect(decide(1, 1, 2)['page'], true);
      expect(decide(1, 1, 3)['page'], false);
    }, skip: !soAvailable);

    test('stops for no more history and for a scrollable list', () {
      expect(decide(0, 0, 0, hasMore: false)['stop'], 'no_more_history');
      expect(decide(0, 0, 0, canScroll: true)['stop'], 'can_scroll');
    }, skip: !soAvailable);
  });
}
