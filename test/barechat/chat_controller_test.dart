// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() => SharedPreferences.setMockInitialValues({}));

  // covers: REQ-MEDIA-038
  group('forwardedContentFor (REQ-MEDIA-038)', () {
    test('preserves url/info/msgtype for an image message', () {
      final event = BCEvent(
        '\$image1',
        senderId: '@alice:example.org',
        body: 'photo.jpg',
        messageType: 'm.image',
        content: {
          'body': 'photo.jpg',
          'msgtype': 'm.image',
          'url': 'mxc://example.org/abc123',
          'info': {'w': 800, 'h': 600, 'mimetype': 'image/jpeg', 'size': 12345},
        },
      );

      final forwarded = forwardedContentFor(event);

      expect(forwarded['msgtype'], 'm.image');
      expect(forwarded['url'], 'mxc://example.org/abc123');
      expect(forwarded['info'], {
        'w': 800,
        'h': 600,
        'mimetype': 'image/jpeg',
        'size': 12345,
      });
      expect(forwarded['body'], 'photo.jpg');
    });

    test(
      'preserves the encrypted file object for an encrypted video message',
      () {
        final event = BCEvent(
          '\$video1',
          senderId: '@alice:example.org',
          body: 'clip.mp4',
          messageType: 'm.video',
          content: {
            'body': 'clip.mp4',
            'msgtype': 'm.video',
            'file': {
              'url': 'mxc://example.org/encrypted',
              'key': {},
              'iv': 'abc',
            },
            'info': {'w': 1920, 'h': 1080, 'duration': 5000},
          },
        );

        final forwarded = forwardedContentFor(event);

        // This is exactly the REQ-MEDIA-038 bug: the old bulk "Forward
        // selected" path only ever sent event.body as plain text, dropping
        // 'file'/'info' entirely for an encrypted attachment.
        expect(forwarded['file'], isA<Map>());
        expect(
          (forwarded['file'] as Map)['url'],
          'mxc://example.org/encrypted',
        );
        expect(forwarded['info'], {'w': 1920, 'h': 1080, 'duration': 5000});
      },
    );

    test(
      'falls back to a plain text message when the event has no content map',
      () {
        final event = BCEvent(
          '\$text1',
          senderId: '@alice:example.org',
          body: 'hello there',
          messageType: 'm.text',
        );

        final forwarded = forwardedContentFor(event);

        expect(forwarded, {'body': 'hello there', 'msgtype': 'm.text'});
      },
    );

    test(
      'never throws building content for an event with no body and no content',
      () {
        final event = BCEvent('\$empty1', senderId: '@alice:example.org');
        final forwarded = forwardedContentFor(event);
        expect(forwarded['body'], '');
        expect(forwarded['msgtype'], 'm.text');
      },
    );
  });

  // covers: REQ-MEDIA-044
  group('mediaBodyFor (REQ-MEDIA-044)', () {
    test('uses the caption when one was actually typed', () {
      expect(mediaBodyFor('photo.jpg', 'Look at this!'), 'Look at this!');
    });

    test('falls back to the filename when no caption is given', () {
      expect(mediaBodyFor('photo.jpg', null), 'photo.jpg');
    });

    test(
      'falls back to the filename for an empty or whitespace-only caption',
      () {
        expect(mediaBodyFor('photo.jpg', ''), 'photo.jpg');
        expect(mediaBodyFor('photo.jpg', '   '), 'photo.jpg');
      },
    );

    test('trims surrounding whitespace off a real caption', () {
      expect(mediaBodyFor('photo.jpg', '  Sunset  '), 'Sunset');
    });
  });

  // covers: REQ-CHAT-056 C3
  group('shouldPrefetchLinkPreviews', () {
    tearDown(() => AppState().setBool(SettingKeys.linkPreviews, false));

    test(
      'off by default — no link in a received message is fetched unasked',
      () async {
        // The default matters on its own: prefetchOG() issues an HTTP GET
        // straight to the linked host, so a default-on setting would leak the
        // user's IP to whatever a stranger linked, before any consent.
        expect(shouldPrefetchLinkPreviews(), isFalse);
      },
    );

    test('follows the linkPreviews setting in both directions', () async {
      await AppState().setBool(SettingKeys.linkPreviews, true);
      expect(shouldPrefetchLinkPreviews(), isTrue);

      await AppState().setBool(SettingKeys.linkPreviews, false);
      expect(shouldPrefetchLinkPreviews(), isFalse);
    });
  });

  // covers: REQ-MEDIA-044
  group('editBodyFor (REQ-MEDIA-044)', () {
    test('a media message uses the typed caption as-is when one was given', () {
      final original = BCEvent(
        '\$img1',
        senderId: '@alice:example.org',
        body: 'photo.jpg',
        messageType: 'm.image',
      );
      expect(editBodyFor(original, 'a new caption'), 'a new caption');
    });

    test('a media message falls back to its own current body when the '
        'caption box is cleared — never sends an empty body', () {
      final original = BCEvent(
        '\$img1',
        senderId: '@alice:example.org',
        body: 'photo.jpg',
        messageType: 'm.image',
      );
      expect(editBodyFor(original, ''), 'photo.jpg');
      expect(editBodyFor(original, '   '), 'photo.jpg');
    });

    test('composes with mediaBodyFor rather than duplicating it: falls back '
        'to a previous caption too, not just a filename', () {
      final original = BCEvent(
        '\$img1',
        senderId: '@alice:example.org',
        body: 'Look at this!',
        messageType: 'm.image',
      );
      expect(editBodyFor(original, ''), 'Look at this!');
    });

    for (final t in kMediaEditMsgTypes) {
      test('applies the same fallback for msgtype $t', () {
        final original = BCEvent(
          '\$m1',
          senderId: '@alice:example.org',
          body: 'clip.mp4',
          messageType: t,
        );
        expect(editBodyFor(original, ''), 'clip.mp4');
        expect(editBodyFor(original, 'new caption'), 'new caption');
      });
    }

    test('a plain text message uses the typed text as-is, whitespace and all '
        '— there is no filename to fall back to', () {
      final original = BCEvent(
        '\$t1',
        senderId: '@alice:example.org',
        body: 'hello',
        messageType: 'm.text',
      );
      expect(editBodyFor(original, ''), '');
      expect(editBodyFor(original, '   '), '   ');
    });

    test('an emote/notice message is not treated as a media edit', () {
      final emote = BCEvent(
        '\$e1',
        senderId: '@alice:example.org',
        body: 'waves',
        messageType: 'm.emote',
      );
      expect(editBodyFor(emote, 'waves again'), 'waves again');
      expect(editBodyFor(emote, ''), '');
    });
  });

  // covers: REQ-E2EE-010
  group('selfDestructReplyContent (REQ-E2EE-010)', () {
    test(
      'carries both the reply relation and the self-destruct expiry field',
      () {
        final content = selfDestructReplyContent(
          text: 'gone soon',
          replyToEventId: '\$original1',
          expiresAtMs: 1234567890,
        );

        expect(content['body'], 'gone soon');
        expect(content['msgtype'], 'm.text');
        expect(content['m.relates_to'], {
          'm.in_reply_to': {'event_id': '\$original1'},
        });
        expect(content[BCEvent.selfDestructContentKey], {
          'expires_at': 1234567890,
        });
      },
    );

    test(
      'round-trips through BCEvent.threadRoot/selfDestructAt exactly like a plain self-destruct message',
      () {
        final content = selfDestructReplyContent(
          text: 'gone soon',
          replyToEventId: '\$original2',
          expiresAtMs: 999,
        );
        final event = BCEvent(
          '\$reply1',
          senderId: '@alice:example.org',
          body: 'gone soon',
          content: content,
        );

        // message_bubble.dart's quoted-reply preview keys off threadRoot...
        expect(event.threadRoot, '\$original2');
        // ...and ChatController._sweepSelfDestructed keys off selfDestructAt —
        // both must survive being carried through sendMessage(json) instead
        // of the native sendReply path.
        expect(event.selfDestructAt, DateTime.fromMillisecondsSinceEpoch(999));
      },
    );

    test(
      'omits m.mentions when there are none, and includes it when given',
      () {
        final withoutMentions = selfDestructReplyContent(
          text: 'hi',
          replyToEventId: '\$e1',
          expiresAtMs: 1,
        );
        expect(withoutMentions.containsKey('m.mentions'), isFalse);

        final withMentions = selfDestructReplyContent(
          text: 'hi @bob',
          replyToEventId: '\$e1',
          expiresAtMs: 1,
          mentions: {
            'user_ids': ['@bob:example.org'],
          },
        );
        expect(withMentions['m.mentions'], {
          'user_ids': ['@bob:example.org'],
        });
      },
    );
  });
}
