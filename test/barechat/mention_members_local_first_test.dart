// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Matching @mentions on send reads the local member list first and goes to the
// full (network) read only when a token is left unmatched.
import 'dart:convert';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Backend implements MatrixBackend, LocalMembersSource {
  _Backend(this.localMembers);
  final List<BCUser> localMembers;
  int full = 0;
  int local = 0;
  final sent = <String>[];

  @override
  Future<String?> sendMessage(String roomId, String contentJson, {String? sendToken}) async {
    sent.add(contentJson);
    return '\$sent${sent.length}';
  }

  @override
  String? get userId => '@me:s.org';

  @override
  Future<List<BCUser>> getMembers(String roomId) async {
    full++;
    return [...localMembers, BCUser('@carol:s.org')];
  }

  @override
  Future<List<BCUser>> getMembersLocal(String roomId) async {
    local++;
    return localMembers;
  }

  /// Stand-in for the core's pure `resolve_mentions` (REQ-CHAT-045; its rules
  /// are tested in Rust): a member is mentioned by `@<local part>`, a token is
  /// unmatched when no member's local part equals it.
  @override
  Future<Map<String, dynamic>> resolveMentions(
    String text,
    List<BCUser> members,
  ) async {
    String localPart(BCUser u) => u.userId.substring(1).split(':').first;
    final tokens = [
      for (final m in RegExp(r'(?:^|\s)@([A-Za-z0-9_][A-Za-z0-9_.-]*)')
          .allMatches(text))
        m.group(1)!,
    ];
    return {
      'user_ids': [
        for (final u in members)
          if (text.contains('@${localPart(u)}')) u.userId,
      ],
      'unmatched': [
        for (final t in tokens)
          if (!members.any((u) => localPart(u) == t)) t,
      ],
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<(ChatController, _Backend)> _make(List<BCUser> localMembers) async {
  SharedPreferences.setMockInitialValues({});
  final b = _Backend(localMembers);
  BareChatBackend.injectTestBackend(b);
  return (ChatController('!r:s.org', BareChatBackend()), b);
}

void main() {
  tearDown(BareChatBackend.resetBackend);

  test('every token matched locally: the full getMembers is never called',
      () async {
    final (c, b) = await _make([BCUser('@bob:s.org', displayName: 'bob')]);
    expect(await c.unmatchedMentions('hi @bob'), isEmpty);
    expect(b.local, 1);
    expect(b.full, 0);
  });

  test('a token the local list lacks: the full read runs once and finds it',
      () async {
    final (c, b) = await _make([BCUser('@bob:s.org', displayName: 'bob')]);
    expect(await c.unmatchedMentions('hi @carol'), isEmpty,
        reason: 'carol is only in the full list');
    expect(b.full, 1);
  });

  test('an empty local list falls back to the full read', () async {
    final (c, b) = await _make(const []);
    expect(await c.unmatchedMentions('hi @carol'), isEmpty);
    expect(b.full, 1);
  });

  test('the send path matches locally first too: a locally known mention '
      'never triggers the full read', () async {
    final (c, b) = await _make([BCUser('@bob:s.org', displayName: 'bob')]);
    await c.sendText('hi @bob');
    expect(b.sent, hasLength(1));
    expect(jsonDecode(b.sent.single)['m.mentions'],
        {'user_ids': ['@bob:s.org']});
    expect(b.local, 1);
    expect(b.full, 0);
  });

  test('the send path falls back to the full read once for a member only '
      'the full list has, and still mentions them', () async {
    final (c, b) = await _make([BCUser('@bob:s.org', displayName: 'bob')]);
    await c.sendText('hi @carol');
    expect(b.sent, hasLength(1));
    expect(jsonDecode(b.sent.single)['m.mentions'],
        {'user_ids': ['@carol:s.org']});
    expect(b.full, 1);
  });
}
