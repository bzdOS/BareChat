// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Unit tests for ScheduledSendUseCase (REQ-CHAT-047), focused on the part
// chat_view.dart's new "Manage" scheduled-messages sheet depends on:
// cancelling an *arbitrary* entry by id, not just the most recently
// scheduled one — the sheet lists every pending message for a room and
// gives each its own Cancel button, wired straight to [cancel].
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/scheduled_send_usecase.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // covers: REQ-CHAT-047
  group('ScheduledSendUseCase.cancel (REQ-CHAT-047)', () {
    test(
      'cancelling a message in the middle of the queue leaves the others untouched',
      () async {
        final usecase = ScheduledSendUseCase(BareChatBackend());
        await usecase.init();
        final future = DateTime.now().add(const Duration(hours: 1));

        final first = await usecase.schedule(
          '!room:example.org',
          'first',
          future,
        );
        final middle = await usecase.schedule(
          '!room:example.org',
          'middle',
          future,
        );
        final last = await usecase.schedule(
          '!room:example.org',
          'last',
          future,
        );

        expect(usecase.forRoom('!room:example.org').map((m) => m.id).toList(), [
          first.id,
          middle.id,
          last.id,
        ]);

        // The old UI could only ever cancel `last` — this is exactly the
        // "arbitrary entry" case it couldn't reach.
        await usecase.cancel(middle.id);

        final remaining = usecase.forRoom('!room:example.org');
        expect(remaining.map((m) => m.text).toList(), ['first', 'last']);
        expect(remaining.any((m) => m.id == middle.id), isFalse);

        usecase.dispose();
      },
    );

    test(
      'forRoom only returns entries for that room, not other rooms\' scheduled messages',
      () async {
        final usecase = ScheduledSendUseCase(BareChatBackend());
        await usecase.init();
        final future = DateTime.now().add(const Duration(hours: 1));

        await usecase.schedule('!roomA:example.org', 'a1', future);
        final b1 = await usecase.schedule('!roomB:example.org', 'b1', future);

        final roomB = usecase.forRoom('!roomB:example.org');
        expect(roomB.length, 1);
        expect(roomB.single.id, b1.id);

        usecase.dispose();
      },
    );

    test('cancelling an unknown id is a no-op, not an error', () async {
      final usecase = ScheduledSendUseCase(BareChatBackend());
      await usecase.init();
      await usecase.schedule(
        '!room:example.org',
        'hi',
        DateTime.now().add(const Duration(hours: 1)),
      );

      await usecase.cancel('sched-does-not-exist');

      expect(usecase.forRoom('!room:example.org').length, 1);
      usecase.dispose();
    });
  });
}
