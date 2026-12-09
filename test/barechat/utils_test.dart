// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Unit tests for pure Dart logic in utils.dart and models.dart.
// These must not touch FFI (run on any platform).
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

void main() {
  setUpAll(() async {
    // REQ-L10N-003/REQ-SMALL-003: formatTimestamp's locale-aware branch
    // goes through intl's DateFormat, which throws for any non-default
    // locale (e.g. 'de_DE' below) until its locale data is loaded.
    await initializeDateFormatting();
  });

  group('BCMembership.parseMembership', () {
    test('maps known memberships', () {
      expect(parseMembership('join'), BCMembership.join);
      expect(parseMembership('invite'), BCMembership.invite);
      expect(parseMembership('leave'), BCMembership.leave);
      expect(parseMembership('knock'), BCMembership.knock);
      expect(parseMembership('ban'), BCMembership.ban);
    });
    test('falls back to unknown', () {
      expect(parseMembership(null), BCMembership.unknown);
      expect(parseMembership('bogus'), BCMembership.unknown);
    });
  });

  group('markdownToHtml', () {
    test('returns null for plain text', () {
      expect(markdownToHtml('hello world'), isNull);
    });
    test('converts bold', () {
      expect(markdownToHtml('**bold**'), contains('<b>bold</b>'));
    });
    test('converts strikethrough', () {
      expect(markdownToHtml('~~gone~~'), contains('<del>gone</del>'));
    });
    test('converts blockquote', () {
      expect(
        markdownToHtml('> quoted\nline'),
        contains('<blockquote>quoted</blockquote>'),
      );
    });
    test('escapes HTML entities', () {
      expect(markdownToHtml('a < b **x**'), contains('a &lt; b'));
    });

    // REQ-CHAT-044: a GFM pipe table now converts to a real <table>, so it
    // renders as an aligned grid (see parseHtmlToStyled) instead of being
    // sent — and later shown — as literal "| a | b |" pipe characters.
    test('converts a GFM pipe table to a real <table>', () {
      final html = markdownToHtml('| a | b |\n|---|---|\n| 1 | 2 |');
      expect(html, isNotNull);
      expect(html, contains('<table>'));
      expect(html, contains('<th>a</th>'));
      expect(html, contains('<th>b</th>'));
      expect(html, contains('<td>1</td>'));
      expect(html, contains('<td>2</td>'));
    });

    test('a table can appear alongside ordinary text on other lines', () {
      final html = markdownToHtml(
        'Results:\n| a | b |\n|---|---|\n| 1 | 2 |\nThanks!',
      );
      expect(html, isNotNull);
      expect(html, startsWith('Results:\n'));
      expect(html, contains('<table>'));
      expect(html, endsWith('\nThanks!'));
    });

    test(
      'plain text with a stray "|" but no separator row is not treated as a table',
      () {
        expect(markdownToHtml('a | b'), isNull);
      },
    );
  });

  group('convertMarkdownTables', () {
    test(
      'returns the input unchanged (same instance) when there is no table',
      () {
        const text = 'just a | pipe, no separator row';
        expect(identical(convertMarkdownTables(text), text), isTrue);
      },
    );

    test('a header + separator with no data rows still converts to a table '
        '(just no <tr> for data)', () {
      final result = convertMarkdownTables('| a | b |\n|---|---|');
      expect(result, '<table><tr><th>a</th><th>b</th></tr></table>');
    });

    test('multiple data rows all convert, in order', () {
      final result = convertMarkdownTables(
        '| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |',
      );
      expect(
        result,
        '<table><tr><th>a</th><th>b</th></tr>'
        '<tr><td>1</td><td>2</td></tr><tr><td>3</td><td>4</td></tr></table>',
      );
    });

    test(
      'a colon-aligned separator row (":---:|:---:") is still recognized',
      () {
        final result = convertMarkdownTables(
          '| a | b |\n|:---:|:---:|\n| 1 | 2 |',
        );
        expect(result, contains('<table>'));
      },
    );
  });

  group('isRtlText', () {
    test('detects Arabic', () {
      expect(isRtlText('مرحبا'), isTrue);
    });
    test('detects Hebrew', () {
      expect(isRtlText('שלום'), isTrue);
    });
    test('false for latin', () {
      expect(isRtlText('hello'), isFalse);
      expect(isRtlText(''), isFalse);
    });
    test('mixed favors majority', () {
      expect(isRtlText('مرحبا مرحبا hello'), isTrue);
      expect(isRtlText('hello hello مرحبا'), isFalse);
    });
  });

  group('stripHtml', () {
    test('strips tags and collapses whitespace', () {
      expect(stripHtml('<p>Hello   <b>world</b></p>'), 'Hello world');
    });
    test('converts br to newline', () {
      expect(stripHtml('a<br/>b'), 'a\nb');
    });
    test('decodes entities', () {
      expect(stripHtml('&amp; &lt;tag&gt;'), '& <tag>');
    });
  });

  group('BCEvent helpers', () {
    test('isEdited detects m.replace relation', () {
      final ev = BCEvent(
        'id',
        eventType: 'm.room.message',
        content: {
          'm.relates_to': {'rel_type': 'm.replace'},
        },
      );
      expect(ev.isEdited, isTrue);
    });
    test('isRedaction detects redaction type', () {
      final ev = BCEvent('id', eventType: 'm.room.redaction');
      expect(ev.isRedaction, isTrue);
    });
    test('plain message is not edited', () {
      final ev = BCEvent(
        'id',
        eventType: 'm.room.message',
        content: {'body': 'hi'},
      );
      expect(ev.isEdited, isFalse);
    });
  });

  group('BCRoom parseMembership fromJson', () {
    test('parses notification counts', () {
      final room = BCRoom.fromJson({
        'id': '!r:server.org',
        'name': 'Test',
        'notification_count': 3,
        'highlight_count': 1,
        'unread_count': 4,
        'has_new_messages': true,
      });
      expect(room.id, '!r:server.org');
      expect(room.notificationCount, 3);
      expect(room.highlightCount, 1);
      expect(room.hasNewMessages, isTrue);
    });
  });

  group('RoomStore merge (incremental sync)', () {
    BCRoom room(
      String id, {
      String? name,
      BCMembership m = BCMembership.join,
      int ts = 0,
    }) => BCRoom(id, name: name, membership: m, latestEventTime: ts);

    test('full batch populates store', () {
      final store = RoomStore();
      store.merge([room('!a', name: 'A'), room('!b', name: 'B')]);
      expect(store.length, 2);
    });

    test('incremental batch updates existing rooms, keeps others', () {
      final store = RoomStore();
      store.merge([room('!a', name: 'A'), room('!b', name: 'B')]);
      // Second sync only reports room A changed (new unread).
      final updated = room('!a', name: 'A2', ts: 100);
      store.merge([updated]);
      expect(store.length, 2);
      expect(store.byId('!a')!.name, 'A2');
      expect(store.byId('!b')!.name, 'B'); // untouched
    });

    // REQ-MISC-017: a room tagged `leave` is no longer dropped the instant
    // that batch is merged — it needs a following batch that still omits
    // it (see room_store.dart's `merge` doc comment for the full
    // one-tick reconciliation rule; test/barechat/room_store_test.dart has
    // the dedicated leave/rejoin-race coverage). This test now asserts the
    // two-tick shape: still present right after the leave is first
    // reported, gone only once a later batch confirms it by omission.
    test('drops left rooms once a later batch confirms the leave', () {
      final store = RoomStore();
      store.merge([room('!a'), room('!b')]);
      store.merge([room('!a', m: BCMembership.leave)]);
      // Not dropped yet — pending reconciliation for one more tick.
      expect(store.length, 2);
      expect(store.byId('!a'), isNotNull);
      // Next tick reports nothing for '!a' at all — real incremental-sync
      // semantics for a room that's genuinely settled as left — so the
      // leave is now confirmed.
      store.merge([]);
      expect(store.length, 1);
      expect(store.byId('!a'), isNull);
    });

    test('preserves isMuted across merge', () {
      final store = RoomStore();
      store.merge([room('!a', name: 'A')]);
      store.byId('!a')!.isMuted = true;
      store.merge([room('!a', name: 'A2')]);
      expect(store.byId('!a')!.isMuted, isTrue);
      expect(store.byId('!a')!.name, 'A2');
    });

    // The room order comes from the core (chat_list.rs); RoomStore keeps
    // contents only.
    test('keeps every merged room with its latest activity (no ordering)', () {
      final store = RoomStore();
      store.merge([room('!a', ts: 1), room('!b', ts: 2)]);
      expect(store.rooms.map((r) => r.id).toSet(), {'!a', '!b'});
      expect(store.byId('!a')!.latestEventTime, 1);
      expect(store.byId('!b')!.latestEventTime, 2);
    });

    // REQ-CHAT-001/009/019/035 regression: BCRoom.copyWith previously had no
    // `newEvents` parameter at all, so every merge of an ALREADY-KNOWN room
    // silently reset its newEvents to [] regardless of what that tick's
    // batch entry carried — ChatController's live sync-merge (and the
    // REQ-CALL-002/003 call-signal watcher, if it ever read the merged
    // store instead of the raw pre-merge batch) would never see a message
    // arrive in a room it had already seen once. Only a brand-new room
    // (the `existing == null` branch, which skips copyWith) ever kept its
    // real newEvents before this fix.
    test('preserves newEvents through a merge of an already-known room '
        '(regression: copyWith used to silently drop this to [])', () {
      final store = RoomStore();
      store.merge([room('!a', name: 'A')]);
      expect(store.byId('!a')!.newEvents, isEmpty);

      final liveEvent = BCEvent(
        '\$evt1',
        senderId: '@bob:localhost',
        body: 'hi',
        messageType: 'm.text',
        originServerTs: 100,
      );
      store.merge([
        BCRoom('!a', name: 'A', latestEventTime: 100, newEvents: [liveEvent]),
      ]);
      expect(store.byId('!a')!.newEvents, hasLength(1));
      expect(store.byId('!a')!.newEvents.first.id, '\$evt1');

      // A later tick that touches the room again but carries no fresh
      // timeline delta must not keep re-reporting the previous tick's
      // event as if it were still new.
      store.merge([BCRoom('!a', name: 'A', latestEventTime: 100)]);
      expect(store.byId('!a')!.newEvents, isEmpty);
    });
  });

  group('mimeTypeFromExtension', () {
    test('maps image extensions', () {
      expect(mimeTypeFromExtension('a.jpg'), 'image/jpeg');
      expect(mimeTypeFromExtension('a.JPEG'), 'image/jpeg');
      expect(mimeTypeFromExtension('a.png'), 'image/png');
      expect(mimeTypeFromExtension('a.gif'), 'image/gif');
      expect(mimeTypeFromExtension('a.webp'), 'image/webp');
      expect(mimeTypeFromExtension('a.heic'), 'image/heic');
      // REQ-CHAT-049 (issue #3114): AVIF was previously unrecognized here,
      // so a picked .avif file fell through to the 'image/jpeg' fallback
      // at its call sites and was sent with the wrong MIME type.
      expect(mimeTypeFromExtension('a.avif'), 'image/avif');
      expect(mimeTypeFromExtension('a.AVIF'), 'image/avif');
    });

    // REQ-FIND-008: the unified picker returns videos alongside images from
    // a single selection, so classifying by extension needs to cover them.
    test('maps video extensions', () {
      expect(mimeTypeFromExtension('clip.mp4'), 'video/mp4');
      expect(mimeTypeFromExtension('clip.MOV'), 'video/quicktime');
      expect(mimeTypeFromExtension('clip.webm'), 'video/webm');
      expect(mimeTypeFromExtension('clip.mkv'), 'video/x-matroska');
    });

    test('returns null for unknown extensions', () {
      expect(mimeTypeFromExtension('a.txt'), isNull);
      expect(mimeTypeFromExtension('noext'), isNull);
    });
  });

  group('msgTypeForMime', () {
    test('classifies video mimetypes as m.video', () {
      expect(msgTypeForMime('video/mp4'), 'm.video');
      expect(msgTypeForMime('video/webm'), 'm.video');
    });

    test('classifies everything else as m.image', () {
      expect(msgTypeForMime('image/jpeg'), 'm.image');
      expect(msgTypeForMime('image/gif'), 'm.image');
      expect(msgTypeForMime('application/octet-stream'), 'm.image');
    });
  });

  group('shortSenderId', () {
    test('strips @ and server part', () {
      expect(shortSenderId('@alice:example.org'), 'alice');
      expect(shortSenderId('@bob:matrix.org'), 'bob');
    });

    test('returns local part unchanged when no @ prefix', () {
      expect(shortSenderId('carol:example.org'), 'carol');
    });
  });

  group('isSameDay', () {
    test('true for same calendar day, false otherwise', () {
      final noon = DateTime(2026, 8, 2, 12).millisecondsSinceEpoch;
      final morning = DateTime(2026, 8, 2, 6).millisecondsSinceEpoch;
      final nextDay = DateTime(2026, 8, 3, 1).millisecondsSinceEpoch;
      expect(isSameDay(noon, morning), isTrue);
      expect(isSameDay(noon, nextDay), isFalse);
    });
  });

  group('formatTimestamp', () {
    test('today shows HH:MM (legacy default when no locale is given)', () {
      final now = DateTime.now();
      final ts = DateTime(
        now.year,
        now.month,
        now.day,
        9,
        5,
      ).millisecondsSinceEpoch;
      expect(formatTimestamp(ts), '09:05');
    });

    // REQ-L10N-003/REQ-SMALL-003: with a locale, today's timestamp goes
    // through intl's DateFormat.jm — 12h+AM/PM for en_US, 24h for de_DE —
    // instead of always being the hardcoded 24h string above.
    test(
      'with a locale, today shows a locale-appropriate clock convention',
      () {
        final now = DateTime.now();
        final ts = DateTime(
          now.year,
          now.month,
          now.day,
          14,
          30,
        ).millisecondsSinceEpoch;
        expect(formatTimestamp(ts, const Locale('en', 'US')), contains('PM'));
        expect(formatTimestamp(ts, const Locale('de', 'DE')), '14:30');
      },
    );

    test('with a locale, an older timestamp varies by locale (D/M order)', () {
      final ts = DateTime.now()
          .subtract(const Duration(days: 20))
          .millisecondsSinceEpoch;
      final en = formatTimestamp(ts, const Locale('en', 'US'));
      final de = formatTimestamp(ts, const Locale('de', 'DE'));
      expect(en, isNot(equals(de)));
    });
  });

  // REQ-CHAT-050: cancelling or failing a device-verification attempt must
  // show a specific, human-readable status — "Verification cancelled" for a
  // plain cancel, "Verification failed: <reason>" for an actual mismatch —
  // not a blank screen or raw exception text.
  group('verificationCancelMessage', () {
    test('a plain user cancel reads "Verification cancelled"', () {
      expect(
        verificationCancelMessage('The user cancelled the verification.'),
        'Verification cancelled',
      );
    });
    test(
      'null/empty reason still reads "Verification cancelled" (falls back to a cancel-flavored default)',
      () {
        expect(verificationCancelMessage(null), 'Verification cancelled');
        expect(verificationCancelMessage(''), 'Verification cancelled');
      },
    );
    test('a mismatch reads "Verification failed: <reason>"', () {
      expect(
        verificationCancelMessage('The SAS did not match.'),
        'Verification failed: The SAS did not match.',
      );
    });
    test(
      'a timeout reads "Verification failed: <reason>" (not silently cancelled)',
      () {
        expect(
          verificationCancelMessage('The verification process timed out.'),
          'Verification failed: The verification process timed out.',
        );
      },
    );
  });

  // REQ-ROOM-026 (#1969): member lists must be sorted by power level
  // (admins/moderators first) instead of the homeserver's arbitrary order.
  group('sortMembersByPowerLevel', () {
    BCUser user(String id, {int? power, String? name}) =>
        BCUser(id, displayName: name, powerLevel: power);

    test('orders admin(100) > moderator(50) > default member(0)', () {
      final sorted = sortMembersByPowerLevel([
        user('@bob:s.org', power: 0),
        user('@admin:s.org', power: 100),
        user('@mod:s.org', power: 50),
      ]);
      expect(sorted.map((u) => u.userId).toList(), [
        '@admin:s.org',
        '@mod:s.org',
        '@bob:s.org',
      ]);
    });

    test(
      'a null power level is treated as 0, sorting below any positive power level',
      () {
        final sorted = sortMembersByPowerLevel([
          user('@none:s.org', power: null),
          user('@mod:s.org', power: 50),
        ]);
        expect(sorted.map((u) => u.userId).toList(), [
          '@mod:s.org',
          '@none:s.org',
        ]);
      },
    );

    test(
      'ties at the same power level break alphabetically by display name',
      () {
        final sorted = sortMembersByPowerLevel([
          user('@z:s.org', power: 50, name: 'Zed'),
          user('@a:s.org', power: 50, name: 'Alice'),
        ]);
        expect(sorted.map((u) => u.userId).toList(), ['@a:s.org', '@z:s.org']);
      },
    );

    test(
      'falls back to user id for the alphabetical tiebreak when displayName is null',
      () {
        final sorted = sortMembersByPowerLevel([
          user('@zzz:s.org', power: 0),
          user('@aaa:s.org', power: 0),
        ]);
        expect(sorted.map((u) => u.userId).toList(), [
          '@aaa:s.org',
          '@zzz:s.org',
        ]);
      },
    );

    test('does not mutate the input list (returns a new sorted list)', () {
      final input = [user('@b:s.org', power: 0), user('@a:s.org', power: 100)];
      final sorted = sortMembersByPowerLevel(input);
      expect(input.map((u) => u.userId).toList(), [
        '@b:s.org',
        '@a:s.org',
      ], reason: 'input unchanged');
      expect(sorted.map((u) => u.userId).toList(), ['@a:s.org', '@b:s.org']);
    });

    test('empty list stays empty', () {
      expect(sortMembersByPowerLevel([]), isEmpty);
    });
  });

  // REQ-ROOM-004: "Open a room; select 'Add to Space'" — the picker's
  // eligibility filter (which joined spaces are valid targets).
  // covers: REQ-ROOM-004
  group('spacesEligibleFor', () {
    BCRoom room(
      String id, {
      bool isSpace = false,
      List<String> children = const [],
    }) => BCRoom(id, isSpace: isSpace, spaceChildren: children);

    test('lists joined spaces, excluding non-spaces', () {
      final rooms = [room('!s1:s.org', isSpace: true), room('!room:s.org')];
      final eligible = spacesEligibleFor(rooms, '!room:s.org');
      expect(eligible.map((r) => r.id).toList(), ['!s1:s.org']);
    });

    test('excludes a space that already contains the room as a child', () {
      final rooms = [
        room('!s1:s.org', isSpace: true, children: ['!room:s.org']),
        room('!s2:s.org', isSpace: true),
        room('!room:s.org'),
      ];
      final eligible = spacesEligibleFor(rooms, '!room:s.org');
      expect(eligible.map((r) => r.id).toList(), ['!s2:s.org']);
    });

    test('excludes the room itself, even if it is a space (no self-add)', () {
      final rooms = [room('!spaceroom:s.org', isSpace: true)];
      expect(spacesEligibleFor(rooms, '!spaceroom:s.org'), isEmpty);
    });

    test('empty when the user has no spaces', () {
      final rooms = [room('!room:s.org')];
      expect(spacesEligibleFor(rooms, '!room:s.org'), isEmpty);
    });
  });

  // REQ-MISC-010 (FC #2827/#991): local per-contact nickname resolution —
  // pure function, real call sites (message_bubble.dart's sender header,
  // member_list.dart) pass AppState().nicknames as [nicknames].
  group('resolveNickname', () {
    test('falls back when no nickname is set for the user', () {
      expect(resolveNickname('@alice:s.org', {}, 'alice'), 'alice');
    });

    test('falls back when a DIFFERENT user has a nickname', () {
      final nicknames = {'@bob:s.org': 'Bobby'};
      expect(resolveNickname('@alice:s.org', nicknames, 'alice'), 'alice');
    });

    test('overrides the fallback when a nickname is set for this user', () {
      final nicknames = {'@alice:s.org': 'Ally'};
      expect(resolveNickname('@alice:s.org', nicknames, 'alice'), 'Ally');
    });

    test('null userId always falls back (nothing to look up)', () {
      final nicknames = {'@alice:s.org': 'Ally'};
      expect(resolveNickname(null, nicknames, 'unknown'), 'unknown');
    });

    test('an empty-string nickname is treated as unset, not a blank name', () {
      final nicknames = {'@alice:s.org': ''};
      expect(resolveNickname('@alice:s.org', nicknames, 'alice'), 'alice');
    });
  });
}
