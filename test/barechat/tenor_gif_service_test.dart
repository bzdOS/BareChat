// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
// REQ-FIND-007: keyword GIF search backed by Tenor. The real network layer
// is mocked here (package:http's MockClient) — live provider connectivity
// with a real Tenor API key was NOT verified as part of this change; see
// HANDOFF/audit notes.
import 'dart:convert';
import 'dart:typed_data';

import 'package:barechat/barechat/domain/tenor_gif_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('TenorGifService.isConfigured', () {
    test('an empty api key is not configured', () {
      final service = TenorGifService(apiKey: '');
      expect(service.isConfigured, isFalse);
    });

    test('a non-empty api key is configured', () {
      final service = TenorGifService(apiKey: 'test-key');
      expect(service.isConfigured, isTrue);
    });
  });

  // covers: REQ-FIND-007
  group('TenorGifService.search', () {
    test(
      'throws GifSearchUnavailable and makes no network call when unconfigured',
      () async {
        var called = false;
        final client = MockClient((request) async {
          called = true;
          return http.Response('{}', 200);
        });
        final service = TenorGifService(client: client, apiKey: '');

        await expectLater(
          service.search('laugh'),
          throwsA(isA<GifSearchUnavailable>()),
        );
        expect(called, isFalse);
      },
    );

    test('an empty query returns no results without a network call', () async {
      var called = false;
      final client = MockClient((request) async {
        called = true;
        return http.Response('{}', 200);
      });
      final service = TenorGifService(client: client, apiKey: 'test-key');

      final results = await service.search('   ');
      expect(results, isEmpty);
      expect(called, isFalse);
    });

    test(
      'parses results from a successful response, preferring tinygif for the preview',
      () async {
        final client = MockClient((request) async {
          expect(request.url.host, 'tenor.googleapis.com');
          expect(request.url.queryParameters['q'], 'laugh');
          expect(request.url.queryParameters['key'], 'test-key');
          return http.Response(
            jsonEncode({
              'results': [
                {
                  'id': 'abc123',
                  'content_description': 'a laughing cat',
                  'media_formats': {
                    'gif': {'url': 'https://tenor.example/abc123.gif'},
                    'tinygif': {'url': 'https://tenor.example/abc123-tiny.gif'},
                  },
                },
                {
                  // No media_formats at all — should be filtered out, not crash.
                  'id': 'broken',
                  'content_description': 'broken entry',
                  'media_formats': <String, dynamic>{},
                },
              ],
            }),
            200,
          );
        });
        final service = TenorGifService(client: client, apiKey: 'test-key');

        final results = await service.search('laugh');
        expect(results, hasLength(1));
        expect(results.single.id, 'abc123');
        expect(
          results.single.previewUrl,
          'https://tenor.example/abc123-tiny.gif',
        );
        expect(results.single.gifUrl, 'https://tenor.example/abc123.gif');
        expect(results.single.description, 'a laughing cat');
      },
    );

    test('throws on a non-200 response', () async {
      final client = MockClient(
        (request) async => http.Response('rate limited', 429),
      );
      final service = TenorGifService(client: client, apiKey: 'test-key');
      await expectLater(service.search('laugh'), throwsA(anything));
    });

    test('throws on a network failure', () async {
      final client = MockClient(
        (request) async => throw Exception('no network'),
      );
      final service = TenorGifService(client: client, apiKey: 'test-key');
      await expectLater(service.search('laugh'), throwsA(anything));
    });
  });

  group('TenorGifService.download', () {
    test('returns the response bytes on success', () async {
      final bytes = Uint8List.fromList([1, 2, 3, 4]);
      final client = MockClient(
        (request) async => http.Response.bytes(bytes, 200),
      );
      final service = TenorGifService(client: client, apiKey: 'test-key');

      final result = await service.download(
        const TenorGif(
          id: 'abc',
          previewUrl: '',
          gifUrl: 'https://tenor.example/abc.gif',
          description: '',
        ),
      );
      expect(result, bytes);
    });

    test('throws on a non-200 response', () async {
      final client = MockClient(
        (request) async => http.Response('not found', 404),
      );
      final service = TenorGifService(client: client, apiKey: 'test-key');
      await expectLater(
        service.download(
          const TenorGif(
            id: 'abc',
            previewUrl: '',
            gifUrl: 'https://tenor.example/abc.gif',
            description: '',
          ),
        ),
        throwsA(anything),
      );
    });
  });
}
