// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// MODULE: media_request
// PURPOSE: the one place a request for a picture a message or a profile names
//   is built. Only an mxc reference becomes an address, only the account's own
//   server is asked with the access header, and a redirect elsewhere is
//   followed without it. No other file attaches the header
//   (scripts/check_media_requests.py).
// END_AI_HEADER

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

final _serverName = RegExp(
  r'^[A-Za-z0-9.\-]+(:[0-9]+)?$|^\[[0-9A-Fa-f:.]+\](:[0-9]+)?$',
);
final _mediaId = RegExp(r'^[A-Za-z0-9._~\-]+$');

/// The address of the account's server: the recorded one, else the server name
/// of the user id.
String mediaServerUrl({required String? homeserver, required String? userId}) {
  final hs = (homeserver != null && homeserver.isNotEmpty)
      ? homeserver
      : 'https://${userId?.split(':').last ?? 'matrix.org'}';
  return hs.endsWith('/') ? hs.substring(0, hs.length - 1) : hs;
}

/// The download address of an `mxc://server/id` reference on the account's own
/// server (authenticated media, Matrix spec v1.11+), or '' for anything else:
/// what is not mxc is not loaded.
String resolveMxcUrl(
  String mxcUrl, {
  required String? homeserver,
  required String? userId,
}) {
  if (!mxcUrl.startsWith('mxc://')) return '';
  final parts = mxcUrl.substring('mxc://'.length).split('/');
  if (parts.length != 2 ||
      !_serverName.hasMatch(parts[0]) ||
      !_mediaId.hasMatch(parts[1]) ||
      parts[1] == '.' ||
      parts[1] == '..') {
    return '';
  }
  final base = mediaServerUrl(homeserver: homeserver, userId: userId);
  return '$base$_downloadPath${parts[0]}/${parts[1]}';
}

const _downloadPath = '/_matrix/client/v1/media/download/';

/// The inverse of [resolveMxcUrl]: a download address an earlier version kept
/// (a saved sticker), back as its mxc:// address; anything else as it is.
String mxcOfDownloadAddress(String url) {
  final at = url.indexOf(_downloadPath);
  if (at < 0) return url;
  final parts = url.substring(at + _downloadPath.length).split('/');
  return parts.length == 2 ? 'mxc://${parts[0]}/${parts[1]}' : url;
}

/// What a media request needs to know about the account.
typedef MediaAccess = ({String server, String? token});

/// Whether [uri] is on [server]: scheme, host and port all match.
bool _onServer(Uri uri, String server) {
  final own = Uri.tryParse(server);
  return own != null &&
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      uri.scheme == own.scheme &&
      uri.host.isNotEmpty &&
      uri.host == own.host &&
      uri.port == own.port;
}

/// A picture from the account's own server. An address anywhere else is
/// refused without a request.
@immutable
class MediaImage extends ImageProvider<MediaImage> {
  const MediaImage(this.url);

  final String url;

  /// Test control: the account the requests are made for.
  @visibleForTesting
  static MediaAccess Function()? debugAccess;

  static MediaAccess get _access =>
      debugAccess?.call() ?? BareChatBackend().mediaAccess;

  static final HttpClient _shared = HttpClient()..autoUncompress = false;

  static HttpClient get _client {
    var client = _shared;
    assert(() {
      client = debugNetworkImageHttpClientProvider?.call() ?? client;
      return true;
    }());
    return client;
  }

  @override
  Future<MediaImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<MediaImage>(this);

  @override
  ImageStreamCompleter loadImage(MediaImage key, ImageDecoderCallback decode) {
    final chunks = StreamController<ImageChunkEvent>();
    return MultiFrameImageStreamCompleter(
      codec: _load(key, chunks, decode),
      chunkEvents: chunks.stream,
      scale: 1.0,
      debugLabel: key.url,
    );
  }

  Future<ui.Codec> _load(
    MediaImage key,
    StreamController<ImageChunkEvent> chunks,
    ImageDecoderCallback decode,
  ) async {
    try {
      final access = _access;
      var uri = Uri.tryParse(key.url) ?? Uri();
      if (!_onServer(uri, access.server)) {
        throw NetworkImageLoadException(statusCode: 0, uri: uri);
      }
      // Redirects are followed by hand: the client's own following keeps the
      // header for subdomains.
      for (var hop = 0; hop < 6; hop++) {
        final request = await _client.getUrl(uri);
        request.followRedirects = false;
        final token = access.token;
        if (token != null &&
            token.isNotEmpty &&
            _onServer(uri, access.server)) {
          request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        }
        final response = await request.close();
        final next = response.isRedirect
            ? response.headers.value(HttpHeaders.locationHeader)
            : null;
        if (next != null) {
          await response.drain<void>();
          uri = uri.resolve(next);
          if (uri.scheme != 'https' && uri.scheme != 'http') break;
          continue;
        }
        if (response.statusCode != HttpStatus.ok) {
          await response.drain<void>();
          throw NetworkImageLoadException(
            statusCode: response.statusCode,
            uri: uri,
          );
        }
        final bytes = await consolidateHttpClientResponseBytes(
          response,
          onBytesReceived: (received, total) => chunks.add(
            ImageChunkEvent(
              cumulativeBytesLoaded: received,
              expectedTotalBytes: total,
            ),
          ),
        );
        if (bytes.isEmpty) break;
        return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
      }
      throw NetworkImageLoadException(statusCode: 0, uri: uri);
    } catch (_) {
      // A failed load is not remembered: the next build asks again.
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
      rethrow;
    } finally {
      unawaited(chunks.close());
    }
  }

  @override
  bool operator ==(Object other) => other is MediaImage && other.url == url;

  @override
  int get hashCode => url.hashCode;

  @override
  String toString() => 'MediaImage("$url")';
}

/// The picture of a link preview. The page's own picture, fetched at the
/// user's request, is a plain web address and goes without any header.
ImageProvider previewImage(String url) {
  final uri = Uri.tryParse(url);
  return uri != null && _onServer(uri, BareChatBackend().mediaAccess.server)
      ? MediaImage(url)
      : NetworkImage(url);
}
