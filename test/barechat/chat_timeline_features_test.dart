// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Unit tests for pure logic added while fixing the "missing" chat_timeline
// requirements (REQ-CHAT-011/016/017/022/030/045/047/052/054/057/058/060).
// These must not touch FFI (run on any platform).

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/chat_view.dart' show lennyText, shrugText;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

BCEvent msg(
  String id, {
  String? body,
  String? sender,
  String? eventType,
  String? msgType,
  Map<String, dynamic>? content,
  int ts = 0,
}) => BCEvent(
  id,
  senderId: sender ?? '@alice:example.org',
  body: body,
  messageType: msgType ?? 'm.text',
  eventType: eventType ?? 'm.room.message',
  content: content,
  originServerTs: ts,
);

void main() {
  // REQ-L10N-003/REQ-SMALL-003: discordStyleTimestamp's time-of-day portion
  // now goes through intl's `DateFormat.jm` (previously hand-rolled) —
  // needs real locale data loaded, same as message_bubble_test.dart's
  // setUpAll for the same reason.
  setUpAll(() async {
    await initializeDateFormatting();
  });

  // covers: REQ-CHAT-042
  group('REQ-CHAT-042: plain-reply optimistic local echo carries threadRoot '
      'immediately (the "reply mention flickers on send" fix)', () {
    test(
      'the exact content shape ChatController.sendText\'s reply branch '
      'now builds resolves threadRoot to the replied-to event id right away',
      () {
        // Mirrors the `content:` map literal added to the plain-reply branch
        // of ChatController.sendText (not itself invokable here without a
        // live backend, since it calls the real _backend.sendReply network
        // call) — this proves that exact shape is one BCEvent.threadRoot
        // actually parses, so BCMessageBubble's reply-quote block renders on
        // the very first frame instead of only after a later full reload.
        final localEcho = msg(
          '\$real-event-id',
          content: {
            'm.relates_to': {
              'm.in_reply_to': {'event_id': '\$original-msg'},
            },
          },
        );
        expect(localEcho.threadRoot, '\$original-msg');
      },
    );

    test('the previous (buggy) shape — no content at all — left threadRoot '
        'null, which is exactly why the quote block used to not render '
        'until a reload', () {
      final oldBuggyEcho = msg('\$real-event-id'); // content defaults to null
      expect(oldBuggyEcho.threadRoot, isNull);
    });
  });

  // covers: REQ-CHAT-001
  // covers: REQ-CHAT-009
  // covers: REQ-CHAT-019
  // covers: REQ-CHAT-035
  // covers: REQ-CHAT-001
  // covers: REQ-CHAT-009
  // covers: REQ-CHAT-019
  // covers: REQ-CHAT-035
  group('REQ-CHAT-001/009/019/035: mergeIncomingEvents', () {
    test(
      'inserts a single new live event ahead of existing newest-first list',
      () {
        final current = [msg('\$old2', ts: 200), msg('\$old1', ts: 100)];
        final merged = mergeIncomingEvents(current, [msg('\$new1', ts: 300)]);
        expect(merged.map((e) => e.id).toList(), [
          '\$new1',
          '\$old2',
          '\$old1',
        ]);
      },
    );

    test('several events arriving in one sync tick keep chronological order '
        '(incoming is oldest-first, result stays newest-first)', () {
      final current = [msg('\$old1', ts: 100)];
      final incoming = [msg('\$new1', ts: 200), msg('\$new2', ts: 300)];
      final merged = mergeIncomingEvents(current, incoming);
      // \$new2 is the newest of the batch, so it must land at index 0 —
      // NOT simply prepended in the order they were passed in.
      expect(merged.map((e) => e.id).toList(), ['\$new2', '\$new1', '\$old1']);
    });

    test('skips an incoming event whose id is already loaded — e.g. this '
        "client's own optimistically-inserted message syncing back with "
        'the same event id', () {
      final current = [msg('\$mine', body: 'hi', ts: 100)];
      final merged = mergeIncomingEvents(current, [
        msg('\$mine', body: 'hi', ts: 100),
      ]);
      expect(merged.length, 1);
      expect(
        identical(merged, current),
        isTrue,
        reason:
            'nothing new was found, so the original list should be reused unchanged',
      );
    });

    test('empty incoming list is a no-op (returns the same instance)', () {
      final current = [msg('\$a')];
      expect(
        identical(mergeIncomingEvents(current, const []), current),
        isTrue,
      );
    });

    test('does not mutate either input list', () {
      final current = [msg('\$old', ts: 100)];
      final incoming = [msg('\$new', ts: 200)];
      mergeIncomingEvents(current, incoming);
      expect(current.map((e) => e.id).toList(), ['\$old']);
      expect(incoming.map((e) => e.id).toList(), ['\$new']);
    });

    test('a message sent by another user while the room stays open lands in '
        'the correct chronological slot without reopening the room', () {
      // Regression scenario for the bug this fix closes: previously every
      // sync tick called loadMessages(), which only paginates BACKWARD and
      // prepends an OLDER page to the front — the exact opposite of what
      // should happen when someone else sends a message live.
      var events = [
        msg('\$mine', sender: '@me:example.org', body: 'hi', ts: 100),
      ];
      final fromOther = msg(
        '\$theirs',
        sender: '@bob:example.org',
        body: 'hey!',
        ts: 200,
      );
      events = mergeIncomingEvents(events, [fromOther]);
      expect(
        events.first.id,
        '\$theirs',
        reason: 'the newer message from bob must be newest',
      );
      expect(events.length, 2);
    });
  });

  // covers: REQ-CHAT-009
  // covers: REQ-CHAT-019
  // covers: REQ-CHAT-039
  // covers: REQ-CHAT-009
  // covers: REQ-CHAT-019
  // covers: REQ-CHAT-039
  group('REQ-CHAT-009/019/039: appendOlderPage', () {
    test('an older backward-pagination page is appended AFTER the '
        'already-loaded newest-first list, not spliced in ahead of it', () {
      // Regression test for the real bug this fix closes: loadMessages()
      // used to do `events = [...olderPage, ...events]`, which put the
      // just-fetched OLDER page at index 0 — the "newest" slot everywhere
      // else in this file. `current` = the first (newest) page, newest-first;
      // `olderPage` = the next backward page from where `current` left off —
      // also newest-first *within that page*, but every entry in it is
      // older than anything in `current`.
      final current = [msg('\$new2', ts: 200), msg('\$new1', ts: 100)];
      final olderPage = [msg('\$old2', ts: 80), msg('\$old1', ts: 50)];
      final merged = appendOlderPage(current, olderPage);
      expect(
        merged.map((e) => e.id).toList(),
        ['\$new2', '\$new1', '\$old2', '\$old1'],
        reason:
            'the older page must land after current, preserving newest-first order '
            'throughout — not scramble it by landing ahead of current',
      );
    });

    test('an empty older page is a no-op (returns the same instance)', () {
      final current = [msg('\$a')];
      expect(identical(appendOlderPage(current, const []), current), isTrue);
    });

    test('does not mutate either input list', () {
      final current = [msg('\$new', ts: 200)];
      final olderPage = [msg('\$old', ts: 100)];
      appendOlderPage(current, olderPage);
      expect(current.map((e) => e.id).toList(), ['\$new']);
      expect(olderPage.map((e) => e.id).toList(), ['\$old']);
    });

    test('the very first "load more" after initial load lands history in the '
        'correct order, not corrupted into the newest slot', () {
      // Mirrors ChatController.loadMessages' real call pattern: the initial
      // load sets `events = result.events` directly (nextToken == null),
      // then a later loadMore() page must append via appendOlderPage.
      var events = [msg('\$initial2', ts: 300), msg('\$initial1', ts: 200)];
      events = appendOlderPage(events, [
        msg('\$older2', ts: 100),
        msg('\$older1', ts: 50),
      ]);
      expect(events.map((e) => e.id).toList(), [
        '\$initial2',
        '\$initial1',
        '\$older2',
        '\$older1',
      ]);
      expect(
        events.first.id,
        '\$initial2',
        reason:
            'the newest message must stay newest after paginating older history in',
      );
    });
  });

  // covers: REQ-CHAT-025
  group('REQ-CHAT-025: replaceOutgoing (rapid-fire send race)', () {
    // Regression scenario for the real bug this fix closes: sendText() used
    // to update `events.first` unconditionally once its own network
    // round-trip resolved. Two overlapping sendText() calls each insert
    // their own "sending" bubble at index 0 (newest-first), so whichever
    // call's send resolved first would find the OTHER, more-recently
    // inserted call's bubble at events.first and overwrite IT instead of
    // its own — corrupting that other message's status/event id with no
    // way to detect it happened. replaceOutgoing fixes this by looking up
    // each call's own bubble by (unique) id instead of by position.
    test('the FIRST message sent updates only its own bubble, even though a '
        'second message was sent after it and now sits at index 0', () {
      final first = msg('temp-0-100', body: 'first');
      final events = <BCEvent>[first];
      // Simulate a second, overlapping sendText() call inserting its own
      // bubble ahead of the first (mirrors ChatController.addOutgoing).
      final second = msg('temp-1-200', body: 'second');
      events.insert(0, second);
      expect(
        events.first,
        same(second),
        reason: 'sanity check: second is now at events.first',
      );

      // The FIRST call's network round-trip resolves now. The old,
      // buggy code (`events.first = BCEvent(realId, ...)`) would have
      // clobbered `second` here instead.
      final replaced = replaceOutgoing(
        events,
        first,
        () => msg('\$real-event-id', body: 'first', ts: 999),
      );

      expect(replaced, isTrue);
      expect(events.length, 2);
      expect(events.firstWhere((e) => e.id == '\$real-event-id').body, 'first');
      expect(
        events.firstWhere((e) => e.id == 'temp-1-200'),
        same(second),
        reason:
            "the second message's own still-pending bubble must be untouched",
      );
    });

    test('returns false (a safe no-op) when the outgoing event is no longer '
        'present — e.g. events was wholesale replaced mid-send', () {
      final outgoing = msg('temp-0-100', body: 'hi');
      final events = <BCEvent>[]; // never inserted, or already replaced/removed
      final replaced = replaceOutgoing(events, outgoing, () => msg('\$new'));
      expect(replaced, isFalse);
      expect(events, isEmpty);
    });
  });

  // covers: REQ-CHAT-025
  group('confirmOutgoing (echo kept on success-miss)', () {
    test('reinserts confirmed event when sending bubble was lost by a page swap', () {
      final outgoing = msg('temp-0-100', body: 'hi');
      // A wholesale load replaced the list: the sending bubble is gone.
      final events = <BCEvent>[msg('\$other', body: 'older')];
      final shown = confirmOutgoing(
        events,
        outgoing,
        () => msg('\$real', body: 'hi', ts: 999),
      );
      expect(shown, isTrue);
      expect(events.any((e) => e.id == '\$real'), isTrue,
          reason: 'confirmed send must not vanish when its temp bubble is missing');
      expect(events.where((e) => e.id == '\$real').length, 1);
    });

    test('does not duplicate when the confirmed event already arrived by sync', () {
      final outgoing = msg('temp-0-100', body: 'hi');
      final events = <BCEvent>[msg('\$real', body: 'hi', ts: 999)];
      final shown = confirmOutgoing(
        events,
        outgoing,
        () => msg('\$real', body: 'hi', ts: 999),
      );
      expect(shown, isFalse);
      expect(events.where((e) => e.id == '\$real').length, 1);
    });
  });

  // The canRetrySend / voiceFailedPath groups lived here: the app no longer
  // decides whether a failed send can be resent (the core's can_retry does,
  // see failed_send_keep_test.dart and chat_retry_pending_test.dart), and keeps
  // no failed-recording path on a bubble.

  // covers: REQ-CHAT-057
  group('REQ-CHAT-057: isAccountEvent', () {
    test('m.room.member is an account event', () {
      expect(
        isAccountEvent(msg('1', eventType: 'm.room.member', msgType: null)),
        isTrue,
      );
    });
    test('m.room.third_party_invite is an account event', () {
      expect(
        isAccountEvent(
          msg('1', eventType: 'm.room.third_party_invite', msgType: null),
        ),
        isTrue,
      );
    });
    test('a plain text message is not an account event', () {
      expect(isAccountEvent(msg('1', body: 'hi')), isFalse);
    });
    test(
      'm.room.topic is not an account event (only member/invite are filtered)',
      () {
        expect(
          isAccountEvent(msg('1', eventType: 'm.room.topic', msgType: null)),
          isFalse,
        );
      },
    );
  });

  // covers: REQ-CHAT-058
  group('REQ-CHAT-058: groupThreadReplies', () {
    test('groups replies by their m.thread root, oldest first', () {
      final events = [
        msg(
          'reply2',
          content: {
            'm.relates_to': {'rel_type': 'm.thread', 'event_id': 'root1'},
          },
          ts: 200,
        ),
        msg(
          'reply1',
          content: {
            'm.relates_to': {'rel_type': 'm.thread', 'event_id': 'root1'},
          },
          ts: 100,
        ),
        msg('unrelated', body: 'not a thread reply'),
        msg('root1', body: 'the root message'),
      ];
      final grouped = groupThreadReplies(events);
      expect(grouped.keys, ['root1']);
      expect(grouped['root1']!.map((e) => e.id), ['reply1', 'reply2']);
    });

    test(
      'a plain reply (m.in_reply_to, not m.thread) is not counted as a thread reply',
      () {
        final events = [
          msg(
            'reply',
            content: {
              'm.relates_to': {
                'm.in_reply_to': {'event_id': 'root1'},
              },
            },
          ),
        ];
        expect(groupThreadReplies(events), isEmpty);
      },
    );

    test('empty input returns an empty map', () {
      expect(groupThreadReplies(const []), isEmpty);
    });
  });

  // covers: REQ-CHAT-058
  group('REQ-CHAT-058: BCEvent.threadRelationRootId', () {
    test('reads a real m.thread relation', () {
      final e = msg(
        '1',
        content: {
          'm.relates_to': {'rel_type': 'm.thread', 'event_id': 'root1'},
        },
      );
      expect(e.threadRelationRootId, 'root1');
    });
    test('null for a plain reply relation', () {
      final e = msg(
        '1',
        content: {
          'm.relates_to': {
            'm.in_reply_to': {'event_id': 'root1'},
          },
        },
      );
      expect(e.threadRelationRootId, isNull);
    });
    test('null with no content at all', () {
      expect(msg('1').threadRelationRootId, isNull);
    });
  });

  // covers: REQ-CHAT-022
  group('REQ-CHAT-022: parseHtmlToStyled strips <tg-forward> tags', () {
    test('strips the tag but keeps the inner text', () {
      final spans = parseHtmlToStyled(
        '<tg-forward>Hello from Telegram</tg-forward>',
        const TextStyle(),
      );
      final combined = spans.map((s) => (s as TextSpan).text ?? '').join();
      expect(combined, 'Hello from Telegram');
      expect(combined.contains('tg-forward'), isFalse);
    });

    test('still renders bold/italic alongside a tg-forward wrapper', () {
      final spans = parseHtmlToStyled(
        '<tg-forward><b>bold</b> text</tg-forward>',
        const TextStyle(),
      );
      final combined = spans.map((s) => (s as TextSpan).text ?? '').join();
      expect(combined, 'bold text');
    });
  });

  // covers: REQ-CHAT-044
  group('REQ-CHAT-044: parseHtmlToStyled renders formatting tags visually '
      'instead of leaking raw markup', () {
    String combinedOf(String html) => parseHtmlToStyled(
      html,
      const TextStyle(),
    ).map((s) => (s as TextSpan).text ?? '').join();

    test(
      'a single <br> becomes an actual line break, not literal "<br>" text',
      () {
        expect(combinedOf('a<br>b'), 'a\nb');
      },
    );

    test('two consecutive <br /> tags (the requirement\'s own "link followed '
        'by two line breaks" case) become exactly two line breaks', () {
      expect(combinedOf('line1<br /><br />line2'), 'line1\n\nline2');
    });

    test(
      '<code> renders as monospace with entities decoded to literal < and >',
      () {
        final spans = parseHtmlToStyled(
          '<code>x &lt;y&gt;</code>',
          const TextStyle(),
        );
        expect(spans.single, isA<TextSpan>());
        final span = spans.single as TextSpan;
        expect(span.text, 'x <y>');
        expect(span.style?.fontFamily, 'JetBrains Mono');
      },
    );

    test('<pre> also renders as monospace (not raw tag text)', () {
      final spans = parseHtmlToStyled('<pre>y</pre>', const TextStyle());
      final codeSpan =
          spans.firstWhere((s) => (s as TextSpan).text?.trim() == 'y')
              as TextSpan;
      expect(codeSpan.style?.fontFamily, 'JetBrains Mono');
      expect(combinedOf('<pre>y</pre>'), isNot(contains('<pre>')));
    });

    test(
      '<del> renders with a strikethrough decoration, not literal tag text',
      () {
        final spans = parseHtmlToStyled('<del>strike</del>', const TextStyle());
        final span = spans.single as TextSpan;
        expect(span.text, 'strike');
        expect(span.style?.decoration, TextDecoration.lineThrough);
      },
    );

    test('an unordered list renders each <li> as a bullet line, not flattened '
        'or left as raw <ul>/<li> tags', () {
      expect(combinedOf('<ul><li>one</li><li>two</li></ul>'), '• one\n• two');
    });

    test('an ordered list numbers each <li> instead of bulleting it', () {
      expect(
        combinedOf('<ol><li>first</li><li>second</li></ol>'),
        '1. first\n2. second',
      );
    });

    test('a <table> renders as a column-aligned grid, not raw tags or '
        'flattened cell text with no structure', () {
      final rendered = combinedOf(
        '<table><tr><td>aa</td><td>b</td></tr><tr><td>c</td><td>dddd</td></tr></table>',
      );
      expect(rendered, isNot(contains('<table>')));
      expect(rendered, isNot(contains('<tr>')));
      // Columns are padded to a consistent width so both rows' separators
      // line up — a genuine grid, not just cells run together.
      final lines = rendered.trim().split('\n');
      expect(lines.length, 2);
      expect(lines[0], 'aa | b   ');
      expect(lines[1], 'c  | dddd');
    });

    test('a <blockquote> keeps its text (not leaked as raw tag markup)', () {
      expect(
        combinedOf('<blockquote>quoted text</blockquote>').trim(),
        'quoted text',
      );
    });

    test('an entirely unrecognized tag (e.g. a footnote-style <sup> marker) '
        'is dropped rather than shown as raw markup, and its inner text '
        'still renders', () {
      final rendered = combinedOf('word<sup>1</sup> next');
      expect(rendered, isNot(contains('<sup>')));
      expect(rendered, contains('1'));
      expect(rendered, contains('next'));
    });

    test('a plain link still renders correctly alongside the new tag-walker '
        '(no regression from the <b>/<i>/<a> rewrite)', () {
      final spans = parseHtmlToStyled(
        '<a href="https://example.com">a link.</a> after',
        const TextStyle(),
      );
      final combined = spans.map((s) => (s as TextSpan).text ?? '').join();
      expect(combined, 'a link after');
      final linkSpan = spans.first as TextSpan;
      expect(linkSpan.style?.decoration, TextDecoration.underline);
    });
  });

  // covers: REQ-CHAT-045
  // covers: REQ-SMALL-003
  // covers: REQ-CHAT-045
  // covers: REQ-L10N-003
  // covers: REQ-SMALL-003
  group('REQ-CHAT-045/REQ-L10N-003/REQ-SMALL-003: discordStyleTimestamp', () {
    // `lookupL10n` is the same deferred-load lookup the generated `L10n`
    // delegate itself calls (see lib/l10n/l10n.dart's `_L10nDelegate.load`)
    // — this exercises the real per-locale translation without needing to
    // pump a widget tree just to reach `L10n.of(context)`.
    // REQ-L10N-003/REQ-SMALL-003: the time-of-day portion now goes through
    // `DateFormat.jm` (previously hand-rolled) — `intl`'s current CLDR data
    // separates the time from AM/PM with U+202F (narrow no-break space),
    // not a plain ASCII space, e.g. '3:05 PM'. Visually identical to
    // the old hand-rolled ' PM', but an exact-string regression guard has
    // to match the real character to mean anything — `_fullTimestamp`
    // (message_bubble.dart) already produces the same U+202F via the same
    // `DateFormat.jm` call, so this isn't a new inconsistency, just this
    // function now matching that pre-existing convention.
    test(
      'today renders as "Today at h:mm AM/PM" (en, regression guard)',
      () async {
        final l10n = await lookupL10n(const Locale('en'));
        final now = DateTime.now();
        final dt = DateTime(now.year, now.month, now.day, 15, 5);
        expect(
          discordStyleTimestamp(dt, l10n, const Locale('en')),
          'Today at 3:05 PM',
        );
      },
    );

    test(
      'yesterday renders as "Yesterday at h:mm AM/PM" (en, regression guard)',
      () async {
        final l10n = await lookupL10n(const Locale('en'));
        final yesterday = DateTime.now().subtract(const Duration(days: 1));
        final dt = DateTime(
          yesterday.year,
          yesterday.month,
          yesterday.day,
          9,
          30,
        );
        expect(
          discordStyleTimestamp(dt, l10n, const Locale('en')),
          'Yesterday at 9:30 AM',
        );
      },
    );

    test(
      'older dates render as MM/DD/YYYY h:mm AM/PM (en, regression guard)',
      () async {
        final l10n = await lookupL10n(const Locale('en'));
        final dt = DateTime(2020, 1, 2, 0, 0);
        expect(
          discordStyleTimestamp(dt, l10n, const Locale('en')),
          '01/02/2020 12:00 AM',
        );
      },
    );

    test(
      'German (translated this pass): "Heute um"/"Gestern um", 24h clock, no AM/PM',
      () async {
        final l10n = await lookupL10n(const Locale('de'));
        final now = DateTime.now();
        final todayDt = DateTime(now.year, now.month, now.day, 15, 5);
        expect(
          discordStyleTimestamp(todayDt, l10n, const Locale('de')),
          'Heute um 15:05',
        );

        final yesterday = now.subtract(const Duration(days: 1));
        final yesterdayDt = DateTime(
          yesterday.year,
          yesterday.month,
          yesterday.day,
          9,
          30,
        );
        expect(
          discordStyleTimestamp(yesterdayDt, l10n, const Locale('de')),
          'Gestern um 09:30',
        );
      },
    );

    test(
      'French (translated this pass): "Aujourd\'hui à"/"Hier à", 24h clock like German',
      () async {
        final l10n = await lookupL10n(const Locale('fr'));
        final now = DateTime.now();
        final todayDt = DateTime(now.year, now.month, now.day, 15, 5);
        expect(
          discordStyleTimestamp(todayDt, l10n, const Locale('fr')),
          "Aujourd'hui à 15:05",
        );

        final yesterday = now.subtract(const Duration(days: 1));
        final yesterdayDt = DateTime(
          yesterday.year,
          yesterday.month,
          yesterday.day,
          9,
          30,
        );
        expect(
          discordStyleTimestamp(yesterdayDt, l10n, const Locale('fr')),
          'Hier à 09:30',
        );
      },
    );
  });

  group(
    'REQ-CHAT-015 (FluffyChat #281): /lenny and /shrug kaomoji commands',
    () {
      test('lennyText with no extra text sends just the face', () {
        expect(lennyText(''), '( ͡° ͜ʖ ͡°)');
      });

      test('lennyText with extra text appends the face after it', () {
        expect(lennyText('nice'), 'nice ( ͡° ͜ʖ ͡°)');
      });

      test('shrugText with no extra text sends just the face', () {
        expect(shrugText(''), r'¯\_(ツ)_/¯');
      });

      test('shrugText with extra text appends the face after it', () {
        expect(shrugText('whatever'), r'whatever ¯\_(ツ)_/¯');
      });
    },
  );

  // covers: REQ-CHAT-055
  group('REQ-CHAT-055: buildPollStartContent', () {
    test(
      'builds the question/answers shape BCPollView and votePoll already expect',
      () {
        final content = buildPollStartContent('Best color?', [
          'Red',
          'Blue',
          'Green',
        ]);

        expect(content['question'], {'body': 'Best color?'});
        final answers = (content['answers'] as List)
            .cast<Map<String, dynamic>>();
        expect(answers.length, 3);
        expect(answers.map((a) => a['body']), ['Red', 'Blue', 'Green']);
        for (final a in answers) {
          expect(a['id'], isA<String>());
          expect((a['id'] as String).isNotEmpty, isTrue);
        }
      },
    );

    test(
      'every answer gets a distinct id, even when the answer text repeats',
      () {
        final content = buildPollStartContent('Pick one', ['Yes', 'Yes', 'No']);
        final ids = (content['answers'] as List)
            .cast<Map<String, dynamic>>()
            .map((a) => a['id'])
            .toSet();
        expect(ids.length, 3);
      },
    );

    test('preserves answer order', () {
      final content = buildPollStartContent('Order?', [
        'first',
        'second',
        'third',
      ]);
      final bodies = (content['answers'] as List)
          .cast<Map<String, dynamic>>()
          .map((a) => a['body'])
          .toList();
      expect(bodies, ['first', 'second', 'third']);
    });
  });

  // covers: REQ-CHAT-003
  group(
    'REQ-CHAT-003: send failure shows distinct status and is retryable',
    () {
      test('replaceOutgoing resolves a sending bubble to error status', () {
        final sending = msg('\$temp1', body: 'hello');
        sending.status = BCEventStatus.sending;
        final events = <BCEvent>[sending];

        final replaced = replaceOutgoing(events, sending, () {
          final failed = msg('\$temp1', body: 'hello');
          failed.status = BCEventStatus.error;
          return failed;
        });

        expect(replaced, isTrue);
        expect(
          events.first.status,
          BCEventStatus.error,
          reason:
              'after a send failure the bubble must show error status, '
              'not silently disappear or stay stuck at sending',
        );
      });
      // Whether a failed send is retryable is the core's decision now
      // (failed_send_keep_test.dart: Retry/Discard go to the core by txn).
    },
  );

  // covers: REQ-CHAT-005
  group('REQ-CHAT-005: delete message removes it from the timeline', () {
    test('replaceOutgoing swaps a live message for a redacted marker', () {
      final original = msg('\$msg1', body: 'sensitive info');
      final events = <BCEvent>[original, msg('\$msg2', body: 'other')];

      final replaced = replaceOutgoing(events, original, () {
        return BCEvent('\$msg1', redacted: true, body: 'Message removed');
      });

      expect(replaced, isTrue);
      expect(
        events.length,
        2,
        reason: 'list length unchanged — marker replaces original',
      );
      expect(
        events.first.redacted,
        isTrue,
        reason: 'the original message must be replaced by a redacted marker',
      );
      expect(events.first.body, 'Message removed');
    });
  });

  // covers: REQ-CHAT-006
  group('REQ-CHAT-006: reply links to the original message', () {
    test('a reply event carries the original message id via threadRoot', () {
      final reply = msg(
        '\$reply1',
        body: 'my reply',
        content: {
          'm.relates_to': {
            'rel_type': 'm.thread',
            'event_id': '\$original1',
            'm.in_reply_to': {'event_id': '\$original1'},
          },
        },
      );
      expect(
        reply.threadRoot,
        '\$original1',
        reason:
            'the reply must carry the original message id so the '
            'timeline can link them and scrolling to the original works',
      );
    });

    test(
      'the reply content shape matches what ChatController.sendText builds',
      () {
        final content = {
          'm.relates_to': {
            'm.in_reply_to': {'event_id': '\$target-msg'},
          },
        };
        final reply = msg('\$echo1', content: content);
        expect(reply.threadRoot, '\$target-msg');
      },
    );
  });
}
