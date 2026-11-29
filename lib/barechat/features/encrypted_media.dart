// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_ENCRYPTED_MEDIA
/// purpose: Client-side decrypt-and-render for encrypted (`content.file`)
/// media attachments — the "receive" half of the encrypted-attachment fix
/// (send half: ChatController.sendMedia/sendSticker via
/// BareChatBackend.uploadMediaForRoom/prepareStickerMedia). Every media
/// message sent into an encrypted room now arrives as `content.file`
/// (key/iv/hashes) instead of a plain `content.url`, per the Matrix spec's
/// "Sending encrypted attachments" — the actual AES-CTR-256 decrypt happens
/// in Rust (matrix-sdk-crypto's AttachmentDecryptor, see
/// native/barechat_core/src/lib.rs's barechat_decrypt_media); this file's
/// job is to cache that result for the lifetime of the app session and give
/// Flutter media widgets (Image.file / VideoPlayerController.file /
/// DeviceFileSource) a drop-in swap for the plain-media equivalents
/// (Image.network / VideoPlayerController.networkUrl / UrlSource) wherever a
/// message's `content.file`/`info.thumbnail_file` may be present instead of
/// `content.url`/`info.thumbnail_url`.
///
/// Room/user avatars are NOT covered here and shouldn't be: avatars live in
/// room/profile *state*, not the encrypted timeline, and are never
/// encrypted attachments per spec — see bc_avatar.dart, left untouched.
// END_ENCRYPTED_MEDIA
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter/material.dart';

/// Decrypts an encrypted attachment to a local plaintext cache file via the
/// Rust FFI job (barechat_decrypt_media), de-duplicating concurrent requests
/// for the same attachment within this app session.
///
/// The on-disk cache itself (keyed by the attachment's own mxc id, so a
/// repeat call is a cheap disk hit rather than a re-download+re-decrypt)
/// lives on the Rust side — this class only avoids kicking off a second,
/// redundant FFI job while the first one for the same attachment is still
/// in flight (e.g. two widgets for the same event rebuilding at once).
class EncryptedMediaCache {
  EncryptedMediaCache._();
  static final Map<String, Future<String?>> _inflight = {};

  /// event id -> room id, filled where a room's events are loaded, so the
  /// core can index decrypted media per room (erased when the room is
  /// forgotten). Memory only; media of an unregistered event is still
  /// stored encrypted, just not attributable to a room.
  static final Map<String, String> _roomOfEvent = {};
  static void noteRoom(String roomId, Iterable<String> eventIds) {
    for (final id in eventIds) {
      _roomOfEvent[id] = roomId;
    }
  }

  /// mxc urls (content.url/file.url and thumbnail) of an event's media.
  static List<String> mediaUrlsOf(Map<String, dynamic>? content) {
    if (content == null) return const [];
    final out = <String>[];
    void add(Object? v) {
      final s = v?.toString();
      if (s != null && s.startsWith('mxc://')) out.add(s);
    }

    add(content['url']);
    final f = content['file'];
    if (f is Map) add(f['url']);
    final info = content['info'];
    if (info is Map) {
      add(info['thumbnail_url']);
      final t = info['thumbnail_file'];
      if (t is Map) add(t['url']);
    }
    return out;
  }

  /// [jobId] should be stable and unique per attachment (e.g. the owning
  /// event's id, with a suffix like `:thumb` for its thumbnail) so
  /// decrypting several messages' media concurrently — e.g. scrolling a
  /// timeline with a few encrypted images in view — doesn't collide on one
  /// Rust job slot (barechat_decrypt_media's doc comment explains why).
  /// [file] is the raw `file` object from `content.file` or
  /// `info.thumbnail_file`. Returns the local plaintext file path, or null
  /// on failure (a transient failure is retried on the next call — nothing
  /// here caches an error).
  static Future<String?> resolve(String jobId, Map<String, dynamic> file) {
    final key = file['url']?.toString() ?? jobId;
    return _inflight.putIfAbsent(key, () async {
      try {
        final room = _roomOfEvent[jobId.split(':').first];
        final payload = room == null ? file : {...file, 'room_id': room};
        return await BareChatBackend().decryptMedia(jobId, jsonEncode(payload));
      } catch (_) {
        return null;
      } finally {
        _inflight.remove(key);
      }
    });
  }
}

/// Drop-in replacement for `Image.network(resolveMxc(...))` at a message
/// media call site that might be an encrypted attachment: pass [url]
/// (already resolved via resolveMxc) for the plain case, or [file] (the raw
/// `content.file`/`info.thumbnail_file` map, plus a unique [jobId]) for the
/// encrypted one — exactly one of [url]/[file] is expected, mirroring the
/// spec's mutually-exclusive `url`/`file` content shapes.
///
/// [errorBuilder]/[loadingBuilder] mirror `Image.network`'s own so existing
/// call sites keep their bespoke error/loading chrome unchanged; for the
/// encrypted path there is no real byte-progress to report, so
/// [loadingBuilder] (if given) is called once with a synthetic zero-progress
/// event while the decrypt job is in flight.
class BCMediaImage extends StatelessWidget {
  final String? url;
  final Map<String, dynamic>? file;
  final String? jobId;
  final BoxFit? fit;
  final double? width;
  final double? height;
  final Widget Function(BuildContext, Object, StackTrace?)? errorBuilder;
  final Widget Function(BuildContext, Widget, ImageChunkEvent?)? loadingBuilder;

  const BCMediaImage({
    super.key,
    this.url,
    this.file,
    this.jobId,
    this.fit,
    this.width,
    this.height,
    this.errorBuilder,
    this.loadingBuilder,
  }) : assert(
         file == null || jobId != null,
         'jobId is required alongside file',
       );

  @override
  Widget build(BuildContext context) {
    final f = file;
    if (f == null) {
      return Image.network(
        url ?? '',
        // REQ-MEDIA-039/041: authenticated media (see resolveMxcUrl's doc
        // comment in barechat_backend.dart) needs this on every request —
        // without it, a `resolveMxc`-built URL 401s on any homeserver that
        // requires it (the default on current Synapse).
        headers: BareChatBackend().mediaAuthHeaders,
        fit: fit,
        width: width,
        height: height,
        errorBuilder: errorBuilder,
        loadingBuilder: loadingBuilder,
      );
    }
    return FutureBuilder<String?>(
      future: EncryptedMediaCache.resolve(jobId!, f),
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          // Mirrors Image.network's own loadingBuilder contract (called
          // with a non-null progress while the "download" — here, the
          // decrypt job — is in flight): well-behaved callers show a
          // placeholder over [child] and ignore it, so a plain SizedBox is
          // fine as [child] since there's nothing real to show yet.
          final placeholder = SizedBox(width: width, height: height);
          return loadingBuilder?.call(
                context,
                placeholder,
                const ImageChunkEvent(
                  cumulativeBytesLoaded: 0,
                  expectedTotalBytes: null,
                ),
              ) ??
              placeholder;
        }
        final path = snapshot.data;
        if (path == null) {
          return errorBuilder?.call(
                context,
                snapshot.error ?? 'decrypt failed',
                snapshot.stackTrace,
              ) ??
              const SizedBox.shrink();
        }
        final image = Image.file(
          File(path),
          fit: fit,
          width: width,
          height: height,
          errorBuilder: errorBuilder,
        );
        // Matching the other half of Image.network's contract: a
        // null-progress call, with [child] now the actual (decrypted)
        // image, so a caller written as `if (progress == null) return
        // child;` (the standard pattern, and what every call site here
        // does) shows it rather than getting stuck on the loading branch.
        return loadingBuilder?.call(context, image, null) ?? image;
      },
    );
  }
}
