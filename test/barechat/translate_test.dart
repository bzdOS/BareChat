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
// Translator directly via an injected http.Client; chat_view_translate_
// failure_test.dart covers the caller's new error message.
import 'dart:convert';

import 'package:barechat/barechat/domain/translate.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('Translator.translate', () {
    test('returns the server\'s translatedText on a 200 response', () async {
      final client = MockClient(
        (request) async =>
            http.Response(jsonEncode({'translatedText': 'Bonjour'}), 200),
      );
      final translator = Translator(client: client);

      expect(await translator.translate('Hello'), 'Bonjour');
    });

    test(
      'throws (never silently returns the input) on a non-200 response',
      () async {
        final client = MockClient(
          (request) async => http.Response('Service Unavailable', 503),
        );
        final translator = Translator(client: client);

        await expectLater(translator.translate('Hello'), throwsA(anything));
      },
    );

    test(
      'throws (never silently returns the input) on a network error',
      () async {
        final client = MockClient(
          (request) async => throw Exception('connection reset'),
        );
        final translator = Translator(client: client);

        await expectLater(translator.translate('Hello'), throwsA(anything));
      },
    );

    test('throws on a malformed body with no translatedText field', () async {
      final client = MockClient(
        (request) async => http.Response(jsonEncode({'ok': true}), 200),
      );
      final translator = Translator(client: client);

      await expectLater(translator.translate('Hello'), throwsA(anything));
    });
  });
}
