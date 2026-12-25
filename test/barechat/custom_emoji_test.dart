// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
// REQ-EMOJI-006/REQ-EMOJI-019: inline `:shortcode:` custom-emoji rendering
// (MSC2545 "Image Packs" — im.ponies.room_emotes) — the feature this app
// previously had no version of at all (only full m.sticker messages sent
// from a room's pack via the picker; see the audit's prior gap note).
//
// Covers, per this pass's own verification checklist:
//  - account-data/state-event parsing (parseCustomEmojiPack, chat_controller.dart)
//  - shortcode-to-widget resolution (customEmojiSpans + a real BCMessageBubble
//    widget test showing an actual Image for a known shortcode)
//  - an unknown/unmatched shortcode falling back to plain, unrendered text
import 'package:barechat/barechat/features/media_request.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart'
    show parseCustomEmojiPack, mergeCustomEmojiPacks;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  // Mirrors message_bubble_test.dart's own setUpAll: BCMessageBubble reads
  // BareChatBackend().userId (for the @mentions-me check) even for a plain
  // m.text message, so a bare `late` field left uninitialized throws before
  // any of the widget tests below get to render anything.
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });

  group('parseCustomEmojiPack (MSC2545 image-pack account-data parsing)', () {
    // covers: REQ-FIND-013
    test('null/empty/"{}" all mean "no custom emoji"', () {
      expect(parseCustomEmojiPack(null), <String, String>{});
      expect(parseCustomEmojiPack(''), <String, String>{});
      expect(parseCustomEmojiPack('{}'), <String, String>{});
    });

    test(
      'extracts shortcode -> mxc URL for a plain image entry (no usage array)',
      () {
        final result = parseCustomEmojiPack(
          '{"blob_cat": {"url": "mxc://example.org/abc123"}}',
        );
        expect(result, {'blob_cat': 'mxc://example.org/abc123'});
      },
    );

    test('keeps an entry explicitly tagged usage: ["emoticon"]', () {
      final result = parseCustomEmojiPack(
        '{"party": {"url": "mxc://x/1", "usage": ["emoticon"]}}',
      );
      expect(result, {'party': 'mxc://x/1'});
    });

    test('keeps an entry tagged with both usages', () {
      final result = parseCustomEmojiPack(
        '{"party": {"url": "mxc://x/1", "usage": ["emoticon", "sticker"]}}',
      );
      expect(result, {'party': 'mxc://x/1'});
    });

    test(
      'drops an entry tagged usage: ["sticker"] only — not meant for inline text',
      () {
        final result = parseCustomEmojiPack(
          '{"sticker_only": {"url": "mxc://x/2", "usage": ["sticker"]}}',
        );
        expect(result, <String, String>{});
      },
    );

    test('skips an entry with no url', () {
      final result = parseCustomEmojiPack(
        '{"broken": {"usage": ["emoticon"]}}',
      );
      expect(result, <String, String>{});
    });

    test('malformed JSON degrades to an empty map instead of throwing', () {
      expect(parseCustomEmojiPack('not json'), <String, String>{});
      expect(parseCustomEmojiPack('[1,2,3]'), <String, String>{});
    });

    test(
      'combines several packs worth of images (as barechat_get_room_image_pack merges them)',
      () {
        final result = parseCustomEmojiPack(
          '{"blob_cat": {"url": "mxc://x/1"}, "party_parrot": {"url": "mxc://x/2", "usage": ["emoticon"]}}',
        );
        expect(result, {'blob_cat': 'mxc://x/1', 'party_parrot': 'mxc://x/2'});
      },
    );
  });

  group('mergeCustomEmojiPacks (REQ-EMOJI-006: room + user-level MSC2545 packs)', () {
    test('both null/empty means no custom emoji at all', () {
      expect(
        mergeCustomEmojiPacks(roomPackRaw: null, userPackRaw: null),
        <String, String>{},
      );
      expect(
        mergeCustomEmojiPacks(roomPackRaw: '{}', userPackRaw: '{}'),
        <String, String>{},
      );
    });

    test('room-only pack: user pack absent entirely', () {
      final result = mergeCustomEmojiPacks(
        roomPackRaw: '{"blob_cat": {"url": "mxc://x/1"}}',
        userPackRaw: null,
      );
      expect(result, {'blob_cat': 'mxc://x/1'});
    });

    test(
      'user-only pack: room has none (e.g. a room with no image_pack state event)',
      () {
        final result = mergeCustomEmojiPacks(
          roomPackRaw: '{}',
          userPackRaw: '{"my_wave": {"url": "mxc://x/2"}}',
        );
        expect(result, {'my_wave': 'mxc://x/2'});
      },
    );

    test('distinct shortcodes from both packs all survive together', () {
      final result = mergeCustomEmojiPacks(
        roomPackRaw: '{"room_only": {"url": "mxc://x/room"}}',
        userPackRaw: '{"user_only": {"url": "mxc://x/user"}}',
      );
      expect(result, {
        'room_only': 'mxc://x/room',
        'user_only': 'mxc://x/user',
      });
    });

    test(
      'shortcode collision: the ROOM pack entry wins over the user pack',
      () {
        final result = mergeCustomEmojiPacks(
          roomPackRaw: '{"wave": {"url": "mxc://x/from_room"}}',
          userPackRaw: '{"wave": {"url": "mxc://x/from_user"}}',
        );
        expect(result, {'wave': 'mxc://x/from_room'});
      },
    );

    test(
      'usage filtering still applies independently to each pack before merging',
      () {
        final result = mergeCustomEmojiPacks(
          roomPackRaw:
              '{"room_sticker_only": {"url": "mxc://x/1", "usage": ["sticker"]}}',
          userPackRaw:
              '{"user_sticker_only": {"url": "mxc://x/2", "usage": ["sticker"]}}',
        );
        expect(result, <String, String>{});
      },
    );

    test(
      'malformed raw JSON on one side degrades that side to empty, other side unaffected',
      () {
        final result = mergeCustomEmojiPacks(
          roomPackRaw: 'not json',
          userPackRaw: '{"ok": {"url": "mxc://x/1"}}',
        );
        expect(result, {'ok': 'mxc://x/1'});
      },
    );
  });

  group('hasCustomEmojiMatch', () {
    test('false when the emoji map is empty, regardless of body text', () {
      expect(hasCustomEmojiMatch('hi :blob_cat: there', const {}), isFalse);
    });

    test('false when the body has no shortcode-shaped token at all', () {
      expect(
        hasCustomEmojiMatch('just plain text', {'blob_cat': 'mxc://x/1'}),
        isFalse,
      );
    });

    test(
      'false for a shortcode-shaped token that is not a known key (e.g. a timestamp)',
      () {
        expect(
          hasCustomEmojiMatch('meet at 12:30:45', {'blob_cat': 'mxc://x/1'}),
          isFalse,
        );
      },
    );

    test('true when a known shortcode actually appears in the body', () {
      expect(
        hasCustomEmojiMatch('hi :blob_cat: there', {'blob_cat': 'mxc://x/1'}),
        isTrue,
      );
    });
  });

  group('customEmojiSpans (pure span-building, no widget tree needed)', () {
    const style = TextStyle(fontSize: 14);
    InlineSpan img(String shortcode, String url) =>
        WidgetSpan(child: Text('<$shortcode:$url>'));

    test('empty emoji map returns the text untouched as a single span', () {
      final spans = customEmojiSpans(
        'hi :blob_cat: there',
        const {},
        style,
        img,
      );
      expect(spans, hasLength(1));
      expect((spans.single as TextSpan).text, 'hi :blob_cat: there');
    });

    test(
      'a known shortcode becomes the image span, surrounding text preserved',
      () {
        final spans = customEmojiSpans(
          'hi :blob_cat: there',
          {'blob_cat': 'mxc://x/1'},
          style,
          img,
        );
        expect(spans, hasLength(3));
        expect((spans[0] as TextSpan).text, 'hi ');
        expect(spans[1], isA<WidgetSpan>());
        expect((spans[2] as TextSpan).text, ' there');
      },
    );

    test(
      'an unknown (unmatched) shortcode-shaped token passes through as literal text',
      () {
        final spans = customEmojiSpans(
          'hi :not_a_real_emoji: there',
          {
            'blob_cat': 'mxc://x/1',
          }, // map is non-empty, just doesn't contain this key
          style,
          img,
        );
        // No match at all -> falls back to the single-span "untouched" shape,
        // identical to the empty-map case, and the literal text (colons
        // included) survives byte-for-byte.
        expect(spans, hasLength(1));
        expect((spans.single as TextSpan).text, 'hi :not_a_real_emoji: there');
      },
    );

    test(
      'a mix of known and unknown shortcodes in one body: only the known one is replaced',
      () {
        final spans = customEmojiSpans(
          ':blob_cat: and :not_a_real_emoji: and :blob_cat: again',
          {'blob_cat': 'mxc://x/1'},
          style,
          img,
        );
        final texts = spans.whereType<TextSpan>().map((s) => s.text).toList();
        final widgetCount = spans.whereType<WidgetSpan>().length;
        expect(widgetCount, 2); // both :blob_cat: occurrences resolved
        expect(texts.join(), contains(':not_a_real_emoji:'));
      },
    );

    test('several distinct known shortcodes each resolve independently', () {
      final spans = customEmojiSpans(
        ':a: :b:',
        {'a': 'mxc://x/a', 'b': 'mxc://x/b'},
        style,
        img,
      );
      expect(spans.whereType<WidgetSpan>(), hasLength(2));
    });
  });

  group('BCMessageBubble renders real inline custom emoji (widget-level)', () {
    BCEvent event(String id, {required String body}) => BCEvent(
      id,
      senderId: '@alice:example.org',
      senderName: 'Alice',
      body: body,
      messageType: 'm.text',
      eventType: 'm.room.message',
      originServerTs: DateTime.now().millisecondsSinceEpoch,
    );

    Widget bubbleOf(BCEvent e, {Map<String, String> customEmoji = const {}}) {
      final bubble = BCMessageBubble(
        event: e,
        roomId: '!room:example.org',
        outgoing: false,
        reactions: const [],
        resolveMxc: (s) => s, // identity — no real network resolution needed
        onReact: (_) {},
        onDelete: () {},
        customEmoji: customEmoji,
      );
      return MaterialApp(home: Scaffold(body: bubble));
    }

    /// m.text bodies with an emoji-image span render via
    /// RichText(text: TextSpan(...)), which `find.text()` (Text/EditableText
    /// only) doesn't see for the literal-text portions — same technique
    /// message_bubble_test.dart's own `richTextContaining` helper uses.
    Finder richTextContaining(String substring) => find.byWidgetPredicate(
      (w) => w is RichText && w.text.toPlainText().contains(substring),
    );

    testWidgets(
      'a known shortcode renders as a real inline Image, not literal text',
      (tester) async {
        await tester.pumpWidget(
          bubbleOf(
            event('1', body: 'hi :blob_cat: there'),
            customEmoji: {'blob_cat': 'mxc://example.org/abc123'},
          ),
        );
        await tester.pump();

        expect(find.byType(Image), findsOneWidget);
        final image = tester.widget<Image>(find.byType(Image));
        final provider = image.image as MediaImage;
        expect(provider.url, 'mxc://example.org/abc123');

        // The raw `:blob_cat:` token itself is gone from the message BODY's
        // own text — it became the image span above, not a literal run of
        // text — even though the image's own Tooltip legitimately carries
        // ':blob_cat:' as its hover/accessibility label (a separate RichText
        // this check deliberately doesn't match, via the "hi"+"there"
        // fingerprint of the actual body text).
        final bodyText = richTextContaining('hi');
        expect(bodyText, findsOneWidget);
        expect(
          (tester.widget<RichText>(bodyText).text.toPlainText()).contains(
            ':blob_cat:',
          ),
          isFalse,
        );
      },
    );

    testWidgets(
      'an unknown shortcode falls back to plain, unrendered text (no change in behavior)',
      (tester) async {
        await tester.pumpWidget(
          bubbleOf(
            event('1', body: 'hi :not_a_real_emoji: there'),
            // Room has a pack, just not one containing this shortcode — the
            // message falls all the way back to the ordinary (pre-existing)
            // plain-text rendering path, exactly as if this feature didn't
            // exist for this particular message.
            customEmoji: {'blob_cat': 'mxc://example.org/abc123'},
          ),
        );
        await tester.pump();

        expect(find.byType(Image), findsNothing);
        expect(find.textContaining(':not_a_real_emoji:'), findsOneWidget);
      },
    );

    testWidgets(
      'a mix of known and unknown shortcodes: only the known one becomes an image',
      (tester) async {
        await tester.pumpWidget(
          bubbleOf(
            event('1', body: 'real :blob_cat: fake :not_a_real_emoji: end'),
            customEmoji: {'blob_cat': 'mxc://example.org/abc123'},
          ),
        );
        await tester.pump();

        expect(find.byType(Image), findsOneWidget);
        // The body's own RichText (fingerprinted via "real"/"fake"/"end",
        // words that only ever appear in the message body, never in the
        // image's own Tooltip label) still literally contains the unknown
        // token but not the resolved one.
        final bodyText = richTextContaining('real');
        expect(bodyText, findsOneWidget);
        final bodyPlainText = tester
            .widget<RichText>(bodyText)
            .text
            .toPlainText();
        expect(bodyPlainText.contains(':not_a_real_emoji:'), isTrue);
        expect(bodyPlainText.contains(':blob_cat:'), isFalse);
      },
    );

    testWidgets(
      'no custom emoji pack at all: message renders exactly as plain text (no regression)',
      (tester) async {
        await tester.pumpWidget(
          bubbleOf(
            event('1', body: 'hi :blob_cat: there'),
            // customEmoji defaults to const {} — mirrors every pre-existing
            // call site/widget test that never knew about this feature.
          ),
        );
        await tester.pump();

        expect(find.byType(Image), findsNothing);
        expect(find.textContaining(':blob_cat:'), findsOneWidget);
      },
    );
  });
}
