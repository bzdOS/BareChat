// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_TRANSLATE
/// purpose: Message translation via LibreTranslate API (#2603)
// END_TRANSLATE
import 'dart:convert';
import 'package:http/http.dart' as http;

class Translator {
  final String apiUrl;
  final http.Client _client;

  Translator({
    this.apiUrl = 'https://libretranslate.de/translate',
    http.Client? client,
  }) : _client = client ?? http.Client();

  /// Throws on any failure (non-200 response, network error, malformed
  /// body) instead of silently returning [text] unchanged. That used to be
  /// this method's behavior, and it made a failed translation
  /// indistinguishable from a message that was already in the target
  /// language: `chat_view.dart`'s caller only checked `translated != text`,
  /// so a failed API call just looked like nothing happened when the user
  /// tapped "Translate". Let the caller tell those two cases apart and
  /// report a real failure instead of staying silent.
  Future<String> translate(String text, {String to = 'en'}) async {
    final resp = await _client.post(
      Uri.parse(apiUrl),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'q': text, 'source': 'auto', 'target': to}),
    );
    if (resp.statusCode != 200) {
      throw Exception(
        'translate request failed with status ${resp.statusCode}',
      );
    }
    final data = jsonDecode(resp.body);
    final translated = data['translatedText'];
    if (translated is! String) {
      throw Exception('translate response had no translatedText field');
    }
    return translated;
  }
}
