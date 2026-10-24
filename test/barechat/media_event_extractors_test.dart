// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/media_event_extractors.dart';
import 'package:flutter_test/flutter_test.dart';

String _identityResolveMxc(String mxc) =>
    'https://resolved.example/${mxc.replaceFirst('mxc://', '')}';

BCEvent _event(
  Map<String, dynamic>? content, {
  String messageType = 'm.image',
}) => BCEvent('\$event1', messageType: messageType, content: content);

void main() {
  // covers: REQ-MEDIA-029
  group('mediaFileOf (REQ-MEDIA-029)', () {
    test('returns the encrypted file object when present', () {
      final e = _event({
        'file': {'url': 'mxc://x/y', 'key': {}},
      });
      expect(mediaFileOf(e), {'url': 'mxc://x/y', 'key': {}});
    });

    test('returns null for a plain (unencrypted) message', () {
      final e = _event({'url': 'mxc://x/y'});
      expect(mediaFileOf(e), isNull);
    });

    test('returns null when content is null', () {
      expect(mediaFileOf(_event(null)), isNull);
    });
  });

  group('mediaUrlOf', () {
    test('resolves a plain content.url', () {
      final e = _event({'url': 'mxc://server/abc'});
      expect(
        mediaUrlOf(e, _identityResolveMxc),
        'https://resolved.example/server/abc',
      );
    });

    test('returns null for an encrypted message with no plain url', () {
      final e = _event({
        'file': {'url': 'mxc://server/abc'},
      });
      expect(mediaUrlOf(e, _identityResolveMxc), isNull);
    });

    test('returns null for an empty url', () {
      final e = _event({'url': ''});
      expect(mediaUrlOf(e, _identityResolveMxc), isNull);
    });
  });

  group('mediaThumbnailUrlOf / mediaThumbnailFileOf (video poster frames)', () {
    test('resolves info.thumbnail_url', () {
      final e = _event({
        'url': 'mxc://server/video',
        'info': {'thumbnail_url': 'mxc://server/thumb'},
      }, messageType: 'm.video');
      expect(
        mediaThumbnailUrlOf(e, _identityResolveMxc),
        'https://resolved.example/server/thumb',
      );
    });

    test('returns null when there is no thumbnail (older client/platform)', () {
      final e = _event({'url': 'mxc://server/video'}, messageType: 'm.video');
      expect(mediaThumbnailUrlOf(e, _identityResolveMxc), isNull);
      expect(mediaThumbnailFileOf(e), isNull);
    });

    test('reads the encrypted thumbnail file object', () {
      final e = _event({
        'file': {'url': 'mxc://server/video'},
        'info': {
          'thumbnail_file': {'url': 'mxc://server/thumb', 'key': {}},
        },
      }, messageType: 'm.video');
      expect(mediaThumbnailFileOf(e), {'url': 'mxc://server/thumb', 'key': {}});
    });
  });

  group('mediaAspectRatioOf', () {
    test('computes width / height from info.w/info.h', () {
      final e = _event({
        'info': {'w': 1920, 'h': 1080},
      });
      expect(mediaAspectRatioOf(e), closeTo(1920 / 1080, 0.0001));
    });

    test('falls back to 16:9 when dimensions are missing', () {
      expect(mediaAspectRatioOf(_event({})), closeTo(16 / 9, 0.0001));
      expect(mediaAspectRatioOf(_event(null)), closeTo(16 / 9, 0.0001));
    });

    test('falls back to 16:9 for zero/negative dimensions', () {
      expect(
        mediaAspectRatioOf(
          _event({
            'info': {'w': 0, 'h': 100},
          }),
        ),
        closeTo(16 / 9, 0.0001),
      );
      expect(
        mediaAspectRatioOf(
          _event({
            'info': {'w': -10, 'h': 100},
          }),
        ),
        closeTo(16 / 9, 0.0001),
      );
    });
  });

  group('filterMediaEvents (REQ-MEDIA-029: media library search)', () {
    BCEvent named(String id, String body) =>
        BCEvent(id, body: body, messageType: 'm.image');

    test('returns every event unchanged for an empty/blank query', () {
      final events = [named('1', 'holiday.jpg'), named('2', 'receipt.png')];
      expect(filterMediaEvents(events, ''), events);
      expect(filterMediaEvents(events, '   '), events);
    });

    test('matches by filename substring, case-insensitively', () {
      final events = [
        named('1', 'Holiday_Photo.jpg'),
        named('2', 'receipt.png'),
        named('3', 'holiday_video.mp4'),
      ];
      final result = filterMediaEvents(events, 'HOLIDAY');
      expect(result.map((e) => e.id), ['1', '3']);
    });

    test('returns an empty list when nothing matches', () {
      final events = [named('1', 'holiday.jpg')];
      expect(filterMediaEvents(events, 'nonexistent'), isEmpty);
    });

    test('treats a null/empty body as never matching a non-empty query', () {
      final events = [BCEvent('1', messageType: 'm.image')];
      expect(filterMediaEvents(events, 'anything'), isEmpty);
    });
  });
}
