// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The @mention list and the profile sheet show the local member list at once
// and the full list after it. chat_view.dart is too large to pump here, so
// this tests the shared helper both call, plus a source guard that both do.
import 'dart:io';

import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:flutter_test/flutter_test.dart';

import '../mocks/mock_matrix_backend.dart';

class _Backend extends MockMatrixBackend implements LocalMembersSource {
  final events = <String>[];

  @override
  Future<List<BCUser>> getMembers(String roomId) async {
    events.add('full');
    return [BCUser('@a:s.org'), BCUser('@b:s.org')];
  }

  @override
  Future<List<BCUser>> getMembersLocal(String roomId) async {
    events.add('local');
    return [BCUser('@a:s.org')];
  }
}

void main() {
  test('local result is delivered before the full one, and both arrive', () async {
    final b = _Backend();
    final seen = <int>[];
    await readMembersLocalThenFull(
      local: () => roomMembersLocal(b, '!r'),
      full: () => b.getMembers('!r'),
      onMembers: (m) {
        b.events.add('show${m.length}');
        seen.add(m.length);
      },
    );
    expect(b.events, ['local', 'show1', 'full', 'show2']);
    expect(seen, [1, 2]);
  });

  test('a failing local read does not block the full list', () async {
    final seen = <int>[];
    await readMembersLocalThenFull(
      local: () async => throw StateError('no store'),
      full: () async => [BCUser('@a:s.org')],
      onMembers: (m) => seen.add(m.length),
    );
    expect(seen, [1]);
  });

  test('source guard: mentions and profile sheet use the helper', () {
    final src = File('lib/barechat/ui/chat_view.dart').readAsStringSync();
    final calls = RegExp(r'await readMembersLocalThenFull\(').allMatches(src).length;
    expect(calls, 2, reason: '_loadMentions + _ProfileSheet');
    final start = src.indexOf('Future<void> _loadMentions(');
    final body = src.substring(start, src.indexOf('REQ-ROOM-012: leading icon', start));
    expect(body.contains('readMembersLocalThenFull('), isTrue);
  });
}
