// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_OUTGOING_CONTENT
/// purpose: `body` and `content` of an outgoing message: a media caption, a
///   forward, and a media bubble that has no server event yet.
// END_OUTGOING_CONTENT
import 'package:barechat/barechat/domain/models.dart';

/// What the bubble knows before the server does: size and dimensions.
Map<String, dynamic> pendingMediaContent({
  required int size,
  required String mimeType,
  int? width,
  int? height,
  int? durationMs,
}) => {
  'info': <String, dynamic>{
    'size': size,
    'mimetype': mimeType,
    'w': ?width,
    'h': ?height,
    'duration': ?durationMs,
  },
};

/// What a queued bubble carries: the core's word on the local file over what
/// the send itself knew.
Map<String, dynamic>? queuedMediaContent(
  Map<String, dynamic>? sent,
  Map<String, dynamic>? core,
) {
  if (core == null) return sent;
  return {
    ...core,
    'info': {...?(sent?['info'] as Map?), ...?(core['info'] as Map?)},
  };
}

/// REQ-MEDIA-038 (issue forwarding a selected media message must not drop
/// its attachment): the outgoing content for forwarding [event] as a new
/// message — spreads the source event's own content (so `url`/`file`/`info`/
/// `msgtype` for an image/video/file/location survive the forward) over a
/// `body`/`msgtype` base so a plain-text event (with no `content` map at
/// all) still forwards correctly too. A pure function, independent of
/// the controller and the backend, so both the single-message forward
/// path (`ChatController.forwardMessage`) and the multi-select "Forward
/// selected" bulk action (chat_view.dart) share exactly one implementation
/// instead of the bulk path re-deriving (and, previously, getting wrong) its
/// own text-only version.
Map<String, dynamic> forwardedContentFor(BCEvent event) {
  return {
    'body': event.body ?? '',
    'msgtype': event.messageType ?? 'm.text',
    if (event.content != null) ...event.content!,
  };
}

/// REQ-MEDIA-044: an `m.image`/`m.video`/`m.file` message's `body` is
/// [caption] when the sender actually typed one (a real caption, not just
/// whatever happened to be in the composer — e.g. all-whitespace text is
/// treated the same as "no caption"), otherwise it falls back to
/// [filename], matching every send path's pre-existing behavior for a
/// message with no caption. A pure function so both call sites (a staged
/// single-image send in chat_view.dart, and any future caller) share one
/// definition of "what counts as a caption" instead of duplicating the
/// trim-and-check logic.
String mediaBodyFor(String filename, String? caption) {
  final trimmed = caption?.trim();
  return (trimmed != null && trimmed.isNotEmpty) ? trimmed : filename;
}
