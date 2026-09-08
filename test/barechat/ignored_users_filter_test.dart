// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Unit tests for REQ-MOD-002's timeline-side half: ignoring a user
// (member_list.dart's Ignore/Unignore actions, backed by real matrix-sdk
// account-data calls — barechat_ignore_user/barechat_unignore_user) used to
// write real account data but never actually hid anything — the timeline is
// built from the raw `/messages` REST response (barechat_get_messages),
// which carries no such filtering. ChatController.filteredEvents now filters
// by ChatController.ignoredUserIds (populated from the new
// barechat_get_ignored_users FFI call via BareChatBackend.getIgnoredUsers).
//
// Uses a real (but logged-out) ChatController/BareChatBackend, same as
// message_bubble_test.dart/custom_profile_fields_test.dart — there's no
// live Matrix session in a `flutter test` sandbox, but constructing these
// and setting `events`/`ignoredUserIds` directly needs no session at all.
import 'dart:io';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const soPath = 'native/barechat_core/target/debug/libbarechat_core.so';
  final soAvailable = File(soPath).existsSync();

  BCEvent msg(String id, String sender, String body) => BCEvent(
    id,
    senderId: sender,
    body: body,
    messageType: 'm.text',
    eventType: 'm.room.message',
    originServerTs: 0,
  );

  // covers: REQ-MOD-002
  group('REQ-MOD-002: ChatController.filteredEvents hides ignored senders', () {
    test(
      'a message from an ignored sender is filtered out; others are kept',
      () async {
        await BareChatBackend().init();
        final ctrl = ChatController('!room:example.org', BareChatBackend());
        ctrl.events = [
          msg('1', '@alice:example.org', 'hi from alice'),
          msg('2', '@spammer:example.org', 'hi from spammer'),
          msg('3', '@bob:example.org', 'hi from bob'),
        ];
        ctrl.ignoredUserIds = {'@spammer:example.org'};

        final visible = ctrl.filteredEvents.map((e) => e.id).toList();
        expect(visible, ['1', '3']);
      },
      skip: !soAvailable,
    ); // SKIP: $soPath not built — run native/build.sh first

    test(
      'an empty ignore list filters nothing (the common case)',
      () async {
        await BareChatBackend().init();
        final ctrl = ChatController('!room:example.org', BareChatBackend());
        ctrl.events = [
          msg('1', '@alice:example.org', 'hi'),
          msg('2', '@bob:example.org', 'hi'),
        ];
        // ignoredUserIds defaults to {} — never explicitly set here.

        expect(ctrl.filteredEvents.map((e) => e.id).toList(), ['1', '2']);
      },
      skip: !soAvailable,
    ); // SKIP: $soPath not built — run native/build.sh first

    test(
      'a state event with no senderId (senderId == null) is never filtered '
      'out by the ignore check itself',
      () async {
        await BareChatBackend().init();
        final ctrl = ChatController('!room:example.org', BareChatBackend());
        final stateEvent = BCEvent(
          '1',
          eventType: 'm.room.topic',
          body: null,
          originServerTs: 0,
        );
        ctrl.events = [stateEvent];
        ctrl.ignoredUserIds = {'@spammer:example.org'};

        expect(ctrl.filteredEvents.map((e) => e.id).toList(), ['1']);
      },
      skip: !soAvailable,
    ); // SKIP: $soPath not built — run native/build.sh first
  });
}
