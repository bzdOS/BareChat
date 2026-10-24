// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// REQ-MEDIA-*: a session RESTORED from disk (cold start, account switch, or
// a process the OS revived for a push) has no login() call behind it, so
// AuthUseCase.homeserver stays null and every `mxc://` URL was built from the
// userId's server-name part instead — `@user:localhost` on a real homeserver
// became `https://localhost/...`, which cannot resolve, so media silently
// never loaded (ExoPlayer MediaCodec 0 in the 306/335 device runs).
//
// These cover the lookup that BareChatBackend.init() uses to put the recorded
// homeserver back, plus the URL that lookup exists to fix.

import 'package:barechat/barechat/app/account_record.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter_test/flutter_test.dart';

/// An account record as AccountManager persists it.
String record(String userId, String homeserver, String dbPath) =>
    encodeAccountRecord(userId: userId, homeserver: homeserver, dbPath: dbPath);

void main() {
  const standHs = 'https://stand.example:REDACTED';
  const otherHs = 'https://other.example';
  const userA = '@t306_t2d:localhost';
  const userB = '@someone:other.example';
  const dbA = '/data/barechat_a.db';
  const dbB = '/data/barechat_b.db';

  group('persistedHomeserverFor', () {
    test(
      'matches the store path first, so a multi-account install is unambiguous',
      () {
        final records = [
          record(userA, standHs, dbA),
          record(userB, otherHs, dbB),
        ];
        expect(
          persistedHomeserverFor(records, dbPath: dbA, userId: userA),
          standHs,
        );
        expect(
          persistedHomeserverFor(records, dbPath: dbB, userId: userB),
          otherHs,
        );
      },
    );

    test(
      'a store path no record claims still resolves by the session\'s own userId',
      () {
        final records = [record(userA, standHs, dbA)];
        // The store was re-created (wipe-and-relogin) or its path scheme
        // changed between app versions: the path no longer matches, but the
        // session's userId still identifies the same account, and a null here
        // would mean media URLs built from `localhost` again.
        expect(
          persistedHomeserverFor(
            records,
            dbPath: '/data/other.db',
            userId: userA,
          ),
          standHs,
        );
      },
    );

    test(
      'neither a path nor a userId match resolves to null, not to another account',
      () {
        final records = [record(userA, standHs, dbA)];
        expect(
          persistedHomeserverFor(
            records,
            dbPath: '/data/other.db',
            userId: userB,
          ),
          isNull,
        );
      },
    );

    test('falls back to userId when the record predates stored db paths', () {
      // A two-field record (the shape written before dbPath was persisted).
      final records = ['$userA$kAccountRecordSeparator$standHs'];
      expect(
        persistedHomeserverFor(
          records,
          dbPath: '/data/unknown.db',
          userId: userA,
        ),
        standHs,
      );
    });

    test('returns null rather than an empty homeserver', () {
      final records = [record(userA, '', dbA)];
      expect(
        persistedHomeserverFor(records, dbPath: dbA, userId: userA),
        isNull,
      );
    });

    test(
      'null/empty inputs and junk records resolve to null, never to a guess',
      () {
        expect(
          persistedHomeserverFor(const [], dbPath: dbA, userId: userA),
          isNull,
        );
        expect(
          persistedHomeserverFor(['junk', ''], dbPath: dbA, userId: userA),
          isNull,
        );
        expect(
          persistedHomeserverFor(
            [record(userA, standHs, dbA)],
            dbPath: '',
            userId: '',
          ),
          isNull,
        );
      },
    );
  });

  group('media URL of a restored session', () {
    // The defect, stated as an assertion: with no homeserver the URL is
    // built from the server-name part, which for this account is `localhost`
    // — a host that does not serve the homeserver.
    test('a null homeserver yields an unresolvable URL (the bug)', () {
      final url = resolveMxcUrl(
        'mxc://stand.example/abc123',
        homeserver: null,
        userId: userA,
      );
      expect(
        url,
        'https://localhost/_matrix/client/v1/media/download/stand.example/abc123',
      );
    });

    // The fix: the same restored session, with the homeserver init() restored
    // from the account record.
    test('the recorded homeserver yields the stand\'s real media URL', () {
      final records = [record(userA, standHs, dbA)];
      final restored = persistedHomeserverFor(
        records,
        dbPath: dbA,
        userId: userA,
      );
      final url = resolveMxcUrl(
        'mxc://stand.example/abc123',
        homeserver: restored,
        userId: userA,
      );
      expect(
        url,
        '$standHs/_matrix/client/v1/media/download/stand.example/abc123',
      );
    });

    test('a non-mxc URL is passed through untouched', () {
      expect(
        resolveMxcUrl(
          'https://cdn.example/x.png',
          homeserver: standHs,
          userId: userA,
        ),
        'https://cdn.example/x.png',
      );
    });
  });
}
