// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
/// purpose: Pulls the plain-vs-encrypted media fields (`content.url`/
/// `content.file`, `info.thumbnail_url`/`info.thumbnail_file`, `info.w`/
/// `info.h`) out of an `m.image`/`m.video` event's content map.
///
/// Pure functions, independent of any widget or backend singleton, so
/// they're unit-testable directly (see
/// test/barechat/media_event_extractors_test.dart) — factored out of
/// media_library.dart (REQ-MEDIA-029) specifically so that screen's
/// event-field logic isn't only reachable through a widget test that would
/// otherwise need a live BareChatBackend singleton to exercise (this
/// codebase's other large `BareChatBackend()`-coupled screens — chat_view,
/// room_settings — have no widget tests for the same reason; this keeps
/// the *logic* testable even though the screen itself isn't).
import 'package:barechat/barechat/domain/models.dart';

/// The event's own encrypted-attachment file object (`content.file`), or
/// null for a plain (unencrypted-room) message.
Map<String, dynamic>? mediaFileOf(BCEvent event) {
  final f = event.content?['file'];
  return f is Map ? Map<String, dynamic>.from(f) : null;
}

/// The resolved plain download URL (`content.url`, mxc-resolved via
/// [resolveMxc]), or null when the event has no `url` (either it's an
/// encrypted attachment — see [mediaFileOf] — or malformed).
String? mediaUrlOf(BCEvent event, String Function(String) resolveMxc) {
  final u = event.content?['url']?.toString();
  if (u == null || u.isEmpty) return null;
  return resolveMxc(u);
}

/// The resolved poster-frame URL for an `m.video` event (`info.thumbnail_url`),
/// or null when the sender didn't attach one (older client, or a platform
/// without a thumbnail extractor — see video_thumbnailer.dart).
String? mediaThumbnailUrlOf(BCEvent event, String Function(String) resolveMxc) {
  final info = event.content?['info'];
  final t = info is Map ? info['thumbnail_url']?.toString() : null;
  if (t == null || t.isEmpty) return null;
  return resolveMxc(t);
}

/// Encrypted counterpart of [mediaThumbnailUrlOf] — `info.thumbnail_file`.
Map<String, dynamic>? mediaThumbnailFileOf(BCEvent event) {
  final info = event.content?['info'];
  final f = info is Map ? info['thumbnail_file'] : null;
  return f is Map ? Map<String, dynamic>.from(f) : null;
}

/// Aspect ratio (width / height) from the event's own `info.w`/`info.h`,
/// falling back to 16:9 so a message with no dimension metadata still lays
/// out sensibly instead of collapsing to zero or squeezing square
/// (mirrors video_thumbnailer.dart's videoAspectRatioOf).
double mediaAspectRatioOf(BCEvent event) {
  final info = event.content?['info'];
  if (info is Map) {
    final w = info['w'];
    final h = info['h'];
    if (w is num && h is num && w > 0 && h > 0) return w / h;
  }
  return 16 / 9;
}

/// REQ-MEDIA-029: the media library's search field over its already-fetched
/// events — a case-insensitive substring match against each event's
/// filename/caption (`BCEvent.body`). A pure function (like the rest of
/// this file) so the actual matching logic is unit-testable without going
/// through BCMediaLibrary's own network-dependent fetch.
List<BCEvent> filterMediaEvents(List<BCEvent> events, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return events;
  return events.where((e) => (e.body ?? '').toLowerCase().contains(q)).toList();
}
