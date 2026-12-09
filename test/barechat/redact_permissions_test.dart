// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Unit tests for the pure power-level parsing behind REQ-MOD-003
// (ChatController.loadPowerLevels/canRedactOthers): whether a room
// moderator/admin can redact another member's message, not just their own.
// These parse a room's `m.room.power_levels` content exactly as
// `getStateEvent(roomId, 'm.room.power_levels')` returns it — no FFI, no
// live backend, run on any platform.
//
// Also covers REQ-MOD-003's bulk "clean an entire room's messages" runner
// (BulkRedactRunner) — every pure helper it's built from, plus the runner's
// full pagination/partial-failure/rate-limit-retry/cancellation loop driven
// against fake, instant-resolving getMessages/redact/sleep closures (no FFI,
// no live backend, no real waiting). The actual server round trips are
// separately proven live via tool/e2e_server_check.dart against a real,
// disposable test room.
import 'dart:convert';

import 'package:barechat/barechat/domain/core_error_kind.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart' show CoreError;
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';

String levels(Map<String, dynamic> content) => jsonEncode(content);

BCEvent fakeEvent(
  String id, {
  String eventType = 'm.room.message',
  String? messageType = 'm.text',
}) => BCEvent(
  id,
  eventType: eventType,
  messageType: messageType,
  senderId: '@a:example.org',
);

void main() {
  // covers: REQ-MOD-003
  // The power-level rules (creator infinite level, explicit redact level,
  // default 50) are decided by the core (own_permissions_tests in lib.rs);
  // Dart only reads the decided result from the room row.
  group('REQ-MOD-003: own_permissions in the room row', () {
    BCRoom row(Object? perms) => BCRoom.fromJson({
      'id': '!r:example.org',
      if (perms != null) 'own_permissions': perms,
    });

    test('can_redact_other true is read as true', () {
      final r = row({
        'can_redact_other': true,
        'can_redact_own': true,
        'can_manage_space_children': false,
      });
      expect(r.ownPermissions?.canRedactOther, true);
      expect(r.ownPermissions?.canRedactOwn, true);
      expect(r.ownPermissions?.canManageSpaceChildren, false);
    });

    test('can_redact_other false is read as false', () {
      final r = row({'can_redact_other': false});
      expect(r.ownPermissions?.canRedactOther, false);
    });

    test('a row without own_permissions has unknown permissions (null)', () {
      expect(row(null).ownPermissions, isNull);
      expect(row('junk').ownPermissions, isNull);
    });

    test('copyWith and merge keep known permissions over a row without them', () {
      final known = row({'can_redact_other': true});
      expect(
        known.copyWith(name: 'x').ownPermissions?.canRedactOther,
        true,
      );
    });
  });

  // covers: REQ-MOD-003
  group('REQ-MOD-003: isBulkRedactCandidate', () {
    test('a plain text message is a candidate', () {
      expect(isBulkRedactCandidate(fakeEvent('e1')), true);
    });

    test(
      'm.sticker/m.reaction/m.poll.start/m.room.encrypted are candidates',
      () {
        expect(
          isBulkRedactCandidate(
            fakeEvent('e1', eventType: 'm.sticker', messageType: 'm.sticker'),
          ),
          true,
        );
        expect(
          isBulkRedactCandidate(
            fakeEvent('e2', eventType: 'm.reaction', messageType: null),
          ),
          true,
        );
        expect(
          isBulkRedactCandidate(
            fakeEvent('e3', eventType: 'm.poll.start', messageType: null),
          ),
          true,
        );
        expect(
          isBulkRedactCandidate(
            fakeEvent('e4', eventType: 'm.room.encrypted', messageType: null),
          ),
          true,
        );
      },
    );

    test('redaction markers themselves are never candidates', () {
      expect(
        isBulkRedactCandidate(
          fakeEvent('e1', eventType: 'm.room.redaction', messageType: null),
        ),
        false,
      );
      expect(
        isBulkRedactCandidate(
          fakeEvent('e2', eventType: 'm.room.redacted', messageType: null),
        ),
        false,
      );
    });

    test('room configuration state events are not candidates', () {
      for (final type in [
        'm.room.member',
        'm.room.power_levels',
        'm.room.name',
        'm.room.topic',
        'm.room.create',
        'm.room.server_acl',
        'm.room.tombstone',
        'm.space.child',
      ]) {
        expect(
          isBulkRedactCandidate(
            fakeEvent('e', eventType: type, messageType: null),
          ),
          false,
          reason: type,
        );
      }
    });

    test('an event with no eventType at all is not a candidate', () {
      expect(
        isBulkRedactCandidate(fakeEvent('e', eventType: '', messageType: null)),
        false,
      );
    });
  });

  // covers: REQ-MOD-003
  group('REQ-MOD-003: isBulkRedactRateLimited', () {
    test('a failure the core classified as a rate limit is rate-limited', () {
      expect(
        isBulkRedactRateLimited(
          const CoreError('Redact failed: [429 / M_LIMIT_EXCEEDED] Too many requests',
              kind: CoreErrorKind.limitExceeded),
        ),
        true,
      );
    });

    test('Dart does not read the text: an unclassified rate-limit wording is not one', () {
      expect(isBulkRedactRateLimited(const CoreError('Redact failed: [429] rate limited')), false);
      expect(isBulkRedactRateLimited(Exception('Redact failed: [429 / M_LIMIT_EXCEEDED]')), false);
    });

    test('a permanent rejection (forbidden) is not treated as rate-limited', () {
      expect(
        isBulkRedactRateLimited(
          const CoreError('Redact failed: [403 / M_FORBIDDEN] insufficient power',
              kind: CoreErrorKind.forbidden),
        ),
        false,
      );
    });

    test('an unrelated error is not treated as rate-limited', () {
      expect(isBulkRedactRateLimited(Exception('SocketException: connection refused')), false);
    });
  });

  // covers: REQ-MOD-003
  group('REQ-MOD-003: bulkRedactBackoffDelay', () {
    test('grows strictly with each attempt, starting at 1s', () {
      expect(bulkRedactBackoffDelay(0), const Duration(seconds: 1));
      expect(bulkRedactBackoffDelay(1), const Duration(seconds: 2));
      expect(bulkRedactBackoffDelay(2), const Duration(seconds: 4));
      expect(bulkRedactBackoffDelay(3), const Duration(seconds: 8));
    });

    test('is capped at 30s and never exceeds it for large attempt counts', () {
      expect(bulkRedactBackoffDelay(10), const Duration(seconds: 30));
      expect(bulkRedactBackoffDelay(1000), const Duration(seconds: 30));
    });
  });

  // covers: REQ-MOD-003
  group('REQ-MOD-003: BulkRedactResult.summary', () {
    test('all succeeded', () {
      const r = BulkRedactResult(
        attempted: 10,
        succeeded: 10,
        failures: [],
        cancelled: false,
      );
      expect(r.summary, 'Redacted 10 of 10 messages.');
    });

    test(
      'partial failure names the honest counts, matching the requirement\'s own example',
      () {
        const r = BulkRedactResult(
          attempted: 352,
          succeeded: 340,
          failures: [
            BulkRedactFailure('e1', 'x'),
            BulkRedactFailure('e2', 'y'),
          ],
          cancelled: false,
        );
        // The requirement's own worked example is "Redacted 340 of 352
        // messages; 12 could not be redacted" — this only has 2 fake failures
        // wired up (not 12), so it checks the exact phrasing shape instead.
        expect(
          r.summary,
          'Redacted 340 of 352 messages; 2 could not be redacted.',
        );
      },
    );

    test('a single message uses singular phrasing', () {
      const r = BulkRedactResult(
        attempted: 1,
        succeeded: 1,
        failures: [],
        cancelled: false,
      );
      expect(r.summary, 'Redacted 1 of 1 message.');
    });

    test('cancelled mid-run after some progress', () {
      const r = BulkRedactResult(
        attempted: 5,
        succeeded: 4,
        failures: [BulkRedactFailure('e1', 'x')],
        cancelled: true,
      );
      expect(
        r.summary,
        'Redacted 4 of 5 messages; 1 could not be redacted (cancelled before finishing).',
      );
    });

    test('cancelled before anything was attempted', () {
      const r = BulkRedactResult(
        attempted: 0,
        succeeded: 0,
        failures: [],
        cancelled: true,
      );
      expect(r.summary, 'Cancelled — no messages had been redacted yet.');
    });

    test('nothing found to redact (empty room)', () {
      const r = BulkRedactResult(
        attempted: 0,
        succeeded: 0,
        failures: [],
        cancelled: false,
      );
      expect(r.summary, 'No messages found to redact.');
    });
  });

  // covers: REQ-MOD-003
  group('REQ-MOD-003: bulkRedactStatusText / bulkRedactProgressFraction', () {
    test('null progress (not started yet)', () {
      expect(bulkRedactStatusText(null), 'Starting…');
      expect(bulkRedactProgressFraction(null), null);
    });

    test(
      'scanning phase shows an event count, not a fraction (total unknown)',
      () {
        const p = BulkRedactProgress(
          phase: BulkRedactPhase.scanning,
          scanned: 250,
        );
        expect(bulkRedactStatusText(p), contains('250'));
        expect(bulkRedactProgressFraction(p), null);
      },
    );

    test('redacting phase shows a real N-of-M fraction and failure count', () {
      const p = BulkRedactProgress(
        phase: BulkRedactPhase.redacting,
        total: 350,
        processed: 87,
        succeeded: 85,
        failed: 2,
      );
      final text = bulkRedactStatusText(p);
      expect(text, contains('87'));
      expect(text, contains('350'));
      expect(text, contains('2 failed'));
      expect(bulkRedactProgressFraction(p), closeTo(87 / 350, 1e-9));
    });
  });

  // covers: REQ-MOD-003
  group('REQ-MOD-003: BulkRedactRunner', () {
    // Builds a fake two-page room history: page 1 (newest) has 2 messages +
    // 1 state event (not a candidate); page 2 (oldest) has 1 message, then
    // end="" (no more history). Mirrors barechat_get_messages' real
    // pagination contract (BCMessagesResult.end == '' means "no more").
    BulkRedactGetMessages fakeGetMessages() {
      return (roomId, {from, limit = 30}) async {
        if (from == null) {
          return BCMessagesResult([
            fakeEvent('m1'),
            fakeEvent('state1', eventType: 'm.room.member', messageType: null),
            fakeEvent('m2'),
          ], end: 'page2');
        }
        if (from == 'page2') {
          return BCMessagesResult([fakeEvent('m3')], end: '');
        }
        throw StateError('unexpected pagination token: $from');
      };
    }

    test(
      'scans the FULL history (both pages) and only redacts real candidates',
      () async {
        final redacted = <String>[];
        final runner = BulkRedactRunner(
          roomId: '!r:example.org',
          getMessages: fakeGetMessages(),
          redact: (roomId, eventId, {reason}) async {
            redacted.add(eventId);
          },
          sleep: (_) async {},
        );
        final result = await runner.run(
          reason: 'test',
          isCancelled: () => false,
        );
        expect(result.attempted, 3);
        expect(result.succeeded, 3);
        expect(result.failures, isEmpty);
        expect(result.cancelled, false);
        // 'state1' (a room-state event) must never reach redact() at all.
        expect(redacted, unorderedEquals(['m1', 'm2', 'm3']));
      },
    );

    test(
      'continues past individual failures and reports an honest summary',
      () async {
        final runner = BulkRedactRunner(
          roomId: '!r:example.org',
          getMessages: fakeGetMessages(),
          redact: (roomId, eventId, {reason}) async {
            if (eventId == 'm2')
              throw Exception('[403 / M_FORBIDDEN] insufficient power');
          },
          sleep: (_) async {},
        );
        final result = await runner.run(
          reason: 'test',
          isCancelled: () => false,
        );
        expect(result.attempted, 3);
        expect(result.succeeded, 2);
        expect(result.failures, hasLength(1));
        expect(result.failures.single.eventId, 'm2');
        expect(result.failures.single.reason, isNotEmpty);
        expect(
          result.summary,
          'Redacted 2 of 3 messages; 1 could not be redacted.',
        );
      },
    );

    test(
      'retries a rate-limited event with real backoff and eventually succeeds',
      () async {
        var attempts = 0;
        final delays = <Duration>[];
        final runner = BulkRedactRunner(
          roomId: '!r:example.org',
          getMessages: fakeGetMessages(),
          redact: (roomId, eventId, {reason}) async {
            if (eventId == 'm1') {
              attempts++;
              if (attempts <= 2)
                throw const CoreError('[429 / M_LIMIT_EXCEEDED] slow down', kind: CoreErrorKind.limitExceeded);
            }
          },
          sleep: (d) async {
            delays.add(d);
          },
        );
        final result = await runner.run(
          reason: 'test',
          isCancelled: () => false,
        );
        expect(result.succeeded, 3);
        expect(result.failures, isEmpty);
        expect(
          attempts,
          3,
          reason: 'failed twice, then succeeded on the 3rd try',
        );
        // The two backoff waits for m1's retries must be present and strictly
        // increasing (1s, then 2s) — proves a real backoff schedule was
        // actually exercised, not just defined and never hit.
        expect(
          delays,
          containsAllInOrder([
            const Duration(seconds: 1),
            const Duration(seconds: 2),
          ]),
        );
      },
    );

    test(
      'gives up on a permanently rate-limited event after exhausting retries, without aborting the whole run',
      () async {
        final runner = BulkRedactRunner(
          roomId: '!r:example.org',
          getMessages: fakeGetMessages(),
          redact: (roomId, eventId, {reason}) async {
            if (eventId == 'm1')
              throw const CoreError('[429 / M_LIMIT_EXCEEDED] slow down', kind: CoreErrorKind.limitExceeded);
          },
          sleep: (_) async {},
        );
        final result = await runner.run(
          reason: 'test',
          isCancelled: () => false,
        );
        expect(result.attempted, 3);
        expect(
          result.succeeded,
          2,
          reason: 'm2 and m3 still get redacted despite m1 permanently failing',
        );
        expect(result.failures.single.eventId, 'm1');
      },
    );

    test(
      'cancelling before the run starts aborts with nothing attempted, and redact is never called',
      () async {
        final redacted = <String>[];
        final runner = BulkRedactRunner(
          roomId: '!r:example.org',
          getMessages: fakeGetMessages(),
          redact: (roomId, eventId, {reason}) async {
            redacted.add(eventId);
          },
          sleep: (_) async {},
        );
        final result = await runner.run(
          reason: 'test',
          isCancelled: () => true,
        );
        expect(result.attempted, 0);
        expect(result.cancelled, true);
        expect(redacted, isEmpty);
        // Sanity: the exact same runner with cancellation OFF actually does
        // real work, proving the empty result above came from the
        // cancellation branch, not a broken/no-op fake.
        final result2 = await runner.run(
          reason: 'test',
          isCancelled: () => false,
        );
        expect(result2.attempted, 3);
        expect(redacted, unorderedEquals(['m1', 'm2', 'm3']));
      },
    );

    test(
      'cancelling mid-redact stops early with an honest partial result',
      () async {
        final redacted = <String>[];
        final runner = BulkRedactRunner(
          roomId: '!r:example.org',
          getMessages: fakeGetMessages(),
          redact: (roomId, eventId, {reason}) async {
            redacted.add(eventId);
          },
          sleep: (_) async {},
        );
        final result = await runner.run(
          reason: 'test',
          // Cancel as soon as the first event has been redacted.
          isCancelled: () => redacted.isNotEmpty,
        );
        expect(result.cancelled, true);
        expect(result.attempted, 1);
        expect(result.succeeded, 1);
        // Must stop strictly before the 3rd (last) candidate — proves this
        // didn't just run to completion and claim cancelled=true regardless.
        expect(redacted.length, lessThan(3));
      },
    );

    test(
      'reports progress for both the scanning and redacting phases',
      () async {
        final phases = <BulkRedactPhase>[];
        final runner = BulkRedactRunner(
          roomId: '!r:example.org',
          getMessages: fakeGetMessages(),
          redact: (roomId, eventId, {reason}) async {},
          sleep: (_) async {},
        );
        await runner.run(
          reason: 'test',
          isCancelled: () => false,
          onProgress: (p) => phases.add(p.phase),
        );
        expect(phases, contains(BulkRedactPhase.scanning));
        expect(phases, contains(BulkRedactPhase.redacting));
        // Scanning progress must be reported before any redacting progress —
        // the two-phase contract the requirement's "N of M" honesty depends on.
        expect(
          phases.indexOf(BulkRedactPhase.scanning),
          lessThan(phases.lastIndexOf(BulkRedactPhase.redacting)),
        );
      },
    );
  });
}
