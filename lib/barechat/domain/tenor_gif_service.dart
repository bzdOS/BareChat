// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
/// purpose: REQ-FIND-007 (issue #700) — keyword GIF search backed by
/// Tenor's public search API (https://developers.google.com/tenor/guides/quickstart),
/// the same provider Element uses for its own GIF picker. Requires a
/// free-tier API key configured via AppConfig.tenorApiKey; with none
/// configured, [search] fails fast with [GifSearchUnavailable] instead of
/// making a doomed network call, so the UI can show a clear "unavailable"
/// message rather than a mysterious HTTP error.
import 'dart:convert';
import 'dart:typed_data';

import 'package:barechat/config/app_config.dart';
import 'package:http/http.dart' as http;

/// One Tenor search result: a small preview for the results grid, and the
/// full-size GIF url to download and send.
class TenorGif {
  final String id;
  final String previewUrl;
  final String gifUrl;
  final String description;

  const TenorGif({
    required this.id,
    required this.previewUrl,
    required this.gifUrl,
    required this.description,
  });

  factory TenorGif.fromJson(Map<String, dynamic> json) {
    final media = json['media_formats'] as Map<String, dynamic>? ?? const {};
    String urlOf(String key) =>
        (media[key] as Map<String, dynamic>?)?['url']?.toString() ?? '';
    final gif = urlOf('gif');
    final tiny = urlOf('tinygif');
    return TenorGif(
      id: json['id']?.toString() ?? '',
      previewUrl: tiny.isNotEmpty ? tiny : gif,
      gifUrl: gif.isNotEmpty ? gif : tiny,
      description: json['content_description']?.toString() ?? '',
    );
  }
}

/// Thrown by [TenorGifService.search] when no API key is configured — a
/// distinct, user-facing type (rather than a generic Exception) so the UI
/// can show "GIF search unavailable" instead of a raw error string.
class GifSearchUnavailable implements Exception {
  final String message;
  const GifSearchUnavailable([
    this.message =
        'GIF search is unavailable — no Tenor API key is configured for this build.',
  ]);
  @override
  String toString() => message;
}

class TenorGifService {
  TenorGifService({http.Client? client, String? apiKey})
    : _client = client ?? http.Client(),
      _apiKey = apiKey ?? AppConfig.tenorApiKey;

  final http.Client _client;
  final String _apiKey;

  /// Whether *this instance* has a usable key (tests can construct a
  /// service with an explicit key/mock client independent of the real
  /// build-time AppConfig value).
  bool get isConfigured => _apiKey.isNotEmpty;

  Future<List<TenorGif>> search(String query, {int limit = 24}) async {
    if (!isConfigured) throw const GifSearchUnavailable();
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    final uri = Uri.https('tenor.googleapis.com', '/v2/search', {
      'q': trimmed,
      'key': _apiKey,
      'client_key': 'barechat',
      'limit': '$limit',
      'media_filter': 'gif,tinygif',
    });
    final http.Response resp;
    try {
      resp = await _client.get(uri).timeout(const Duration(seconds: 10));
    } catch (e) {
      throw Exception('GIF search request failed: $e');
    }
    if (resp.statusCode != 200) {
      throw Exception('GIF search failed (HTTP ${resp.statusCode})');
    }
    final Map<String, dynamic> data;
    try {
      data = jsonDecode(resp.body) as Map<String, dynamic>;
    } catch (e) {
      throw Exception('GIF search returned an unexpected response: $e');
    }
    final results = (data['results'] as List?) ?? const [];
    return results
        .whereType<Map<String, dynamic>>()
        .map(TenorGif.fromJson)
        .where((g) => g.gifUrl.isNotEmpty)
        .toList();
  }

  /// Downloads the full-size GIF bytes ready to hand to `sendMedia`.
  Future<Uint8List> download(TenorGif gif) async {
    final http.Response resp;
    try {
      resp = await _client
          .get(Uri.parse(gif.gifUrl))
          .timeout(const Duration(seconds: 20));
    } catch (e) {
      throw Exception('GIF download failed: $e');
    }
    if (resp.statusCode != 200) {
      throw Exception('GIF download failed (HTTP ${resp.statusCode})');
    }
    return resp.bodyBytes;
  }

  void dispose() => _client.close();
}
