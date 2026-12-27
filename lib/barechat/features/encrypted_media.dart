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

import 'package:barechat/barechat/features/media_request.dart';
import 'package:barechat/barechat/features/safe_file_name.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter/material.dart';

/// Decrypts an encrypted attachment to a local plaintext cache file via the
/// Rust FFI job (barechat_decrypt_media), de-duplicating concurrent requests
/// for the same attachment within this app session.
///
/// The on-disk cache itself (keyed by the attachment's address and its sender's
/// key, so a repeat call is a cheap disk hit rather than a re-download and a
/// re-decrypt) lives on the Rust side — this class only avoids kicking off a
/// second, redundant FFI job while the first one for the same attachment is
/// still in flight (e.g. two widgets for the same event rebuilding at once).
class EncryptedMediaCache {
  EncryptedMediaCache._();
  static final Map<String, Future<String?>> _inflight = {};
  static final Map<String, String> _resolved = {};

  /// What tells one attachment from another. The address alone does not: it is
  /// the server's word, so the sender's key, counter and checksum go with it.
  static String _idOf(String url, Map<String, dynamic> file) {
    final key = file['key'];
    final hashes = file['hashes'];
    return jsonEncode([
      url,
      if (key is Map) key['k'],
      file['iv'],
      if (hashes is Map) hashes['sha256'],
    ]);
  }

  /// The file [file] already resolved to this session, if it is still there.
  static String? known(Map<String, dynamic> file) {
    final path = _resolved[_idOf(file['url']?.toString() ?? '', file)];
    return path != null && File(path).existsSync() ? path : null;
  }

  /// Raised by [forgetSession]: a lookup started before it records nothing.
  static int _session = 0;

  /// Drops what belongs to the session being left.
  static void forgetSession() {
    _session++;
    _inflight.clear();
    _resolved.clear();
    _roomOfEvent.clear();
  }

  static String? roomOf(String eventId) => _roomOfEvent[eventId];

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

  /// The attachment of an event's [content] as [resolve] takes it: `file` when
  /// it was encrypted, `{url: mxc://…}` when it was not; null without one. An
  /// address that is not mxc:// is no attachment: a player gets a file only.
  /// `ext` names the file a video or sound is played from ([playerExtension]).
  static Map<String, dynamic>? attachmentOf(Map<String, dynamic>? content) {
    final file = content?['file'];
    final url = content?['url']?.toString();
    final Map<String, dynamic> media;
    if (file is Map) {
      media = Map<String, dynamic>.from(file)..remove('ext');
    } else if (url != null && url.startsWith('mxc://')) {
      media = {'url': url};
    } else {
      return null;
    }
    final extension = playerExtension(content);
    if (extension != null) media['ext'] = extension;
    return media;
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
    final id = _idOf(file['url']?.toString() ?? jobId, file);
    // a player's request names the file otherwise than a picture's does
    final key = '$id ${file['ext'] ?? ''}';
    final session = _session;
    return _inflight.putIfAbsent(key, () async {
      try {
        final room = _roomOfEvent[jobId.split(':').first];
        final payload = room == null ? file : {...file, 'room_id': room};
        final path = await BareChatBackend().decryptMedia(
          jobId,
          jsonEncode(payload),
        );
        if (session != _session) return null;
        if (path != null) _resolved[id] = path;
        return path;
      } catch (_) {
        return null;
      } finally {
        if (session == _session) _inflight.remove(key);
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

  /// Shown until the first frame of the media is there (an own send's picture).
  final ImageProvider? underlay;

  /// Called once the media itself is on screen.
  final VoidCallback? onShown;

  const BCMediaImage({
    super.key,
    this.underlay,
    this.onShown,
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

  Widget _under(ImageProvider held) =>
      Image(image: held, width: width, height: height, fit: fit);

  ImageFrameBuilder? get _frames => underlay == null
      ? null
      : (context, child, frame, sync) {
          if (frame == null && !sync) return _under(underlay!);
          onShown?.call();
          return child;
        };

  @override
  Widget build(BuildContext context) {
    final f = file;
    if (f == null) {
      return Image(
        image: MediaImage(url ?? ''),
        fit: fit,
        width: width,
        height: height,
        errorBuilder: errorBuilder,
        loadingBuilder: loadingBuilder,
        frameBuilder: _frames,
        gaplessPlayback: true,
      );
    }
    return FutureBuilder<String?>(
      future: EncryptedMediaCache.resolve(jobId!, f),
      builder: (context, snapshot) {
        // A file resolved before stays on screen while it is asked again.
        final path = snapshot.data ?? EncryptedMediaCache.known(f);
        if (path == null && snapshot.connectionState != ConnectionState.done) {
          final held = underlay;
          if (held != null) return _under(held);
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
          frameBuilder: _frames,
          gaplessPlayback: true,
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
