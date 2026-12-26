// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_TRANSLATE
/// purpose: Message translation via LibreTranslate API (#2603), the HTTP call
///   made by the native core through an injected [TranslateFetch]. A message's
///   text goes to the server only after a yes ([Translator.translateAsked]).
// END_TRANSLATE

import 'package:flutter/foundation.dart' show visibleForTesting;

/// purpose: The one-request transport under [Translator]: it takes the
///   request JSON of the core's `barechat_agent_http_start` (`method`, `url`,
///   `headers`, `body`, `headers_timeout_ms`, `idle_timeout_ms`) and answers
///   its result JSON (`ok`, `status`, `body`, `error_kind`, `error_detail`).
///   Tests inject a fake; the app passes `RustSdkBackend.agentHttp`.
typedef TranslateFetch =
    Future<Map<String, dynamic>> Function(Map<String, dynamic> request);

class Translator {
  final String apiUrl;
  final TranslateFetch? _fetch;

  /// One translation is a short JSON round trip, not a streamed LLM reply:
  /// the core waits this long for the response headers and this long between
  /// two body chunks before it gives up.
  static const _headersTimeout = Duration(seconds: 30);
  static const _idleTimeout = Duration(seconds: 30);

  Translator({
    this.apiUrl = 'https://libretranslate.de/translate',
    TranslateFetch? fetch,
  }) : _fetch = fetch;

  /// The chats whose text the user agreed to send, and to which server; kept
  /// until the app ends and no longer.
  static final Set<String> _agreed = {};

  /// The translation of [text], a message of [chat]. The text leaves the chat's
  /// encryption, so unless that was agreed to for [chat] already, [ask] puts it
  /// to the user, with the server's name. Null, and nothing sent, on a no.
  Future<String?> translateAsked(
    String text, {
    required String chat,
    required Future<bool> Function(String host) ask,
    String to = 'en',
  }) async {
    final yes = '$chat|$apiUrl';
    if (!_agreed.contains(yes)) {
      if (!await ask(Uri.parse(apiUrl).host)) return null;
      _agreed.add(yes);
    }
    return translate(text, to: to);
  }

  /// Sends [text] as it is: the app asks first, through [translateAsked].
  ///
  /// Throws on any failure (non-200 response, network error, malformed
  /// body) instead of silently returning [text] unchanged. That used to be
  /// this method's behavior, and it made a failed translation
  /// indistinguishable from a message that was already in the target
  /// language: `chat_view.dart`'s caller only checked `translated != text`,
  /// so a failed API call just looked like nothing happened when the user
  /// tapped "Translate". Let the caller tell those two cases apart and
  /// report a real failure instead of staying silent.
  @visibleForTesting
  Future<String> translate(String text, {String to = 'en'}) async {
    final fetch = _fetch;
    if (fetch == null) {
      throw Exception('translate transport is not available');
    }
    final resp = await fetch({
      'method': 'POST',
      'url': apiUrl,
      'headers': {'Content-Type': 'application/json'},
      'body': {'q': text, 'source': 'auto', 'target': to},
      'headers_timeout_ms': _headersTimeout.inMilliseconds,
      'idle_timeout_ms': _idleTimeout.inMilliseconds,
    });
    final status = resp['status'];
    final errorKind = resp['error_kind'];
    if (resp['ok'] != true || status != 200) {
      throw Exception(
        errorKind == null
            ? 'translate request failed with status $status'
            : 'translate request failed: $errorKind (${resp['error_detail']})',
      );
    }
    final data = resp['body'];
    final translated = data is Map ? data['translatedText'] : null;
    if (translated is! String) {
      throw Exception('translate response had no translatedText field');
    }
    return translated;
  }
}
