// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Translator.translate() used to swallow every failure (non-200 response,
// network error, malformed body) and return the original text unchanged.
// chat_view.dart's caller (_translateEvent) only checked `translated != text`
// to decide whether to show anything, so a failed translate tap looked
// exactly like a message that was already in the target language — the user
// got no feedback either way. Fixed by having translate() throw instead, so
// the caller can tell "nothing to do" and "it broke" apart. This file tests
// Translator directly via an injected TranslateFetch; chat_view_translate_
// failure_test.dart covers the caller's new error message.
import 'package:barechat/barechat/domain/translate.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _ok(Object? body) => {
  'ok': true,
  'status': 200,
  'body': body,
  'error_kind': null,
  'error_detail': null,
};

void main() {
  group('Translator.translate', () {
    test('returns the server\'s translatedText on a 200 response', () async {
      final translator = Translator(
        fetch: (request) async => _ok({'translatedText': 'Bonjour'}),
      );

      expect(await translator.translate('Hello'), 'Bonjour');
    });

    test('posts a JSON body to the API URL through the transport', () async {
      Map<String, dynamic>? seen;
      final translator = Translator(
        apiUrl: 'https://example.test/translate',
        fetch: (request) async {
          seen = request;
          return _ok({'translatedText': 'Bonjour'});
        },
      );

      await translator.translate('Hello', to: 'fr');

      expect(seen!['method'], 'POST');
      expect(seen!['url'], 'https://example.test/translate');
      expect(seen!['headers'], {'Content-Type': 'application/json'});
      expect(seen!['body'], {'q': 'Hello', 'source': 'auto', 'target': 'fr'});
      expect(seen!['headers_timeout_ms'], isA<int>());
      expect(seen!['idle_timeout_ms'], isA<int>());
    });

    test(
      'throws (never silently returns the input) on a non-200 response',
      () async {
        final translator = Translator(
          fetch: (request) async => {
            'ok': false,
            'status': 503,
            'body': null,
            'error_kind': 'http',
            'error_detail': 'status',
          },
        );

        await expectLater(translator.translate('Hello'), throwsA(anything));
      },
    );

    test(
      'throws (never silently returns the input) on a network error',
      () async {
        final translator = Translator(
          fetch: (request) async => {
            'ok': false,
            'status': null,
            'body': null,
            'error_kind': 'network',
            'error_detail': 'connect',
          },
        );

        await expectLater(translator.translate('Hello'), throwsA(anything));
      },
    );

    test('throws when the transport itself fails', () async {
      final translator = Translator(
        fetch: (request) async => throw Exception('connection reset'),
      );

      await expectLater(translator.translate('Hello'), throwsA(anything));
    });

    test('throws on a malformed body with no translatedText field', () async {
      final translator = Translator(
        fetch: (request) async => _ok({'ok': true}),
      );

      await expectLater(translator.translate('Hello'), throwsA(anything));
    });
  });

  test('nothing is sent without a yes, which lasts for its chat', () async {
    final sent = <Object?>[];
    final asked = <String>[];
    final translator = Translator(
      apiUrl: 'https://t.example/translate',
      fetch: (request) async {
        sent.add((request['body'] as Map)['q']);
        return {
          'ok': true,
          'status': 200,
          'body': {'translatedText': 'done'},
        };
      },
    );
    Future<String?> translate(String chat, bool answer) =>
        translator.translateAsked(
          'secret',
          chat: chat,
          ask: (host) async {
            asked.add(host);
            return answer;
          },
        );

    expect(await translate('@me|!a', false), isNull);
    expect(sent, isEmpty);
    expect(await translate('@me|!a', true), 'done');
    expect(await translate('@me|!a', false), 'done', reason: 'agreed to');
    expect(await translate('@me|!b', false), isNull, reason: 'another chat');
    expect(sent, ['secret', 'secret']);
    expect(asked, ['t.example', 't.example', 't.example']);
  });
}
