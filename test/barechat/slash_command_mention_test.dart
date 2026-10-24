// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Unit tests for REQ-SMALL-004: /kick, /ban, /unban, /invite used to send
// whatever text preceded the first space verbatim to the backend as a
// Matrix user id. Since the composer's own mention autocomplete
// (chat_view.dart's _acceptSuggestion) inserts a member's *display name*
// (falling back to their MXID only when they have none set), picking a
// suggestion for any member who has a display name — the common case —
// produced a target the backend rejects (not a real `@user:server` id),
// and for a multi-word display name, split(' ') alone would only capture
// its first word as the "target", mangling the rest into the reason.
//
// resolveSlashCommandTarget() now resolves the leading `@<name>` against
// the room's member list first, by full display name (however many words)
// or MXID local part, exactly like ChatController.mentionedUserIds already
// does for a plain-text @mention in a regular message body.
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final members = [
    BCUser('@alice:example.org', displayName: 'Alice'),
    BCUser('@bob:example.org', displayName: 'Bob Smith'), // multi-word name
    BCUser('@carol:example.org'), // no display name set
    BCUser('@bobby:example.org', displayName: 'Bob'), // prefix of "Bob Smith"
  ];

  // covers: REQ-SMALL-004
  group('REQ-SMALL-004: resolveSlashCommandTarget', () {
    test('a single-word display name (autocomplete\'s literal insertion) '
        'resolves to the real MXID', () {
      final (userId, reason) = resolveSlashCommandTarget(
        '@Alice spamming',
        members,
      );
      expect(userId, '@alice:example.org');
      expect(reason, 'spamming');
    });

    test(
      'a multi-word display name resolves as ONE target, not split at '
      'the first space (the exact "Bob Smith" bug the requirement names)',
      () {
        final (userId, reason) = resolveSlashCommandTarget(
          '@Bob Smith annoying',
          members,
        );
        expect(userId, '@bob:example.org');
        expect(reason, 'annoying');
      },
    );

    test('a longer name is preferred over a same-prefix shorter name '
        '("Bob" must not shadow "Bob Smith")', () {
      final (userId, reason) = resolveSlashCommandTarget('@Bob Smith', members);
      expect(userId, '@bob:example.org');
      expect(reason, '');
    });

    test('the shorter name alone (no trailing "Smith") still resolves to '
        'its own member', () {
      final (userId, reason) = resolveSlashCommandTarget('@Bob rude', members);
      expect(userId, '@bobby:example.org');
      expect(reason, 'rude');
    });

    test('a member with no display name matches by MXID local part', () {
      final (userId, reason) = resolveSlashCommandTarget(
        '@carol offline',
        members,
      );
      expect(userId, '@carol:example.org');
      expect(reason, 'offline');
    });

    test('a manually-typed full MXID (never contains a space) still works '
        'exactly as before, matching no member name', () {
      final (userId, reason) = resolveSlashCommandTarget(
        '@stranger:elsewhere.org reason here',
        members,
      );
      expect(userId, '@stranger:elsewhere.org');
      expect(reason, 'reason here');
    });

    test('args with no leading "@" falls back to the first whitespace token '
        '(pre-existing behavior, unaffected)', () {
      final (userId, reason) = resolveSlashCommandTarget(
        'plainid some reason',
        members,
      );
      expect(userId, 'plainid');
      expect(reason, 'some reason');
    });

    test('no reason at all (bare target) resolves with an empty remainder', () {
      final (userId, reason) = resolveSlashCommandTarget('@Alice', members);
      expect(userId, '@alice:example.org');
      expect(reason, '');
    });

    test('empty members list never throws, falls back to first-token', () {
      final (userId, reason) = resolveSlashCommandTarget(
        '@Alice reason',
        const [],
      );
      expect(userId, '@Alice');
      expect(reason, 'reason');
    });
  });
}
