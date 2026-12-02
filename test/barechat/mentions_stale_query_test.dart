// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Two overlapping @mention lookups where the older one finishes last: the
// newer suggestions must win. Uses the same guard and helper _loadMentions does.
import 'dart:async';
import 'dart:io';

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('an older keystroke finishing last does not overwrite the newer one',
      () async {
    final guard = LatestCallGuard();
    var shown = '';
    final slow = Completer<List<BCUser>>();
    final fast = Completer<List<BCUser>>();

    Future<void> lookup(String query, Completer<List<BCUser>> c) async {
      final ticket = guard.begin();
      await readMembersLocalThenFull(
        local: () async => [],
        full: () => c.future,
        onMembers: (m) {
          if (!guard.isLatest(ticket)) return;
          shown = '$query:${m.length}';
        },
      );
    }

    final first = lookup('a', slow);
    final second = lookup('ab', fast);
    fast.complete([BCUser('@x:s.org')]);
    await second;
    expect(shown, 'ab:1');
    slow.complete([BCUser('@x:s.org'), BCUser('@y:s.org')]);
    await first;
    expect(shown, 'ab:1', reason: 'the older result arrived last and lost');
  });

  test('source guard: _loadMentions checks the ticket', () {
    final src = File('lib/barechat/ui/chat_view.dart').readAsStringSync();
    final start = src.indexOf('Future<void> _loadMentions(');
    final body = src.substring(start, src.indexOf('REQ-ROOM-012: leading icon', start));
    expect(body.contains('_mentionCalls.begin()'), isTrue);
    expect(body.contains('_mentionCalls.isLatest(ticket)'), isTrue);
  });
}
