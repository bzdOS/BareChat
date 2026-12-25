// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_FACTS

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/widgets/bubble/format.dart';
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';

/// Message `msgtype` values the bubble renders natively. Anything with an
/// unknown msgtype and an unknown event type falls back to a muted
/// "Unsupported message type" placeholder instead of the raw body.
const _knownMessageTypes = <String>{
  'm.text',
  'm.image',
  'm.file',
  'm.audio',
  'm.video',
  'm.location',
  'm.sticker',
  'm.emote',
  'm.notice',
};

/// Event types with dedicated rendering elsewhere (reactions/polls are
/// handled outside the bubble, redactions before the message body).
///
/// REQ-CHAT-046/REQ-MISC-006: MSC3489's live-location beacon pair. Both
/// the still-unstable wire type ruma actually sends
/// (`org.matrix.msc3672.*` — see the Rust doc comments on
/// `barechat_start_location_beacon` et al. for why) and the eventually-
/// stable `m.beacon*` alias are recognized, so this keeps working once
/// MSC3489 (or whichever homeserver/client sends it) moves to the stable
/// name without a client-side change.
const _knownEventTypes = <String>{
  'm.reaction',
  'm.poll.start',
  'm.room.redaction',
  'm.room.redacted',
  'org.matrix.msc3672.beacon_info',
  'm.beacon_info',
  'org.matrix.msc3672.beacon',
  'm.beacon',
};

const beaconInfoEventTypes = <String>{
  'org.matrix.msc3672.beacon_info',
  'm.beacon_info',
};

const beaconEventTypes = <String>{
  'org.matrix.msc3672.beacon',
  'm.beacon',
};

extension BubbleFacts on BCMessageBubbleInputs {
  /// True when this message should render as removed (redacted event).
  /// The core's `redacted` flag is the only source of truth for message
  /// content; the one extra clause is the `m.room.redaction` marker event
  /// itself. A body that merely reads "~redacted~" is ordinary text.
  bool get isRedacted => event.redacted || event.isRedaction;

  /// Formatted edit time for the 'edited' chip tooltip, or null when the
  /// edit carries no timestamp. Matrix stores the replacement body under
  /// `content['m.new_content']`, which has no timestamp field, so this is
  /// normally null and the tooltip keeps its plain 'This message was edited'.
  String? editTimeTooltipFor(Locale locale) {
    final newContent = event.content?['m.new_content'];
    final ts = newContent is Map ? newContent['timestamp'] : null;
    if (ts is! num || ts.toInt() <= 0) return null;
    return fullTimestamp(
      DateTime.fromMillisecondsSinceEpoch(ts.toInt()),
      locale,
    );
  }

  /// Heuristic for a forwarded message: content carries an `m.forward`
  /// sentinel under `m.relates_to`, the legacy `io.element.forward` marker,
  /// or a `<tg-forward>` tag (REQ-CHAT-022, issues #655/#730) — the
  /// Telegram bridge's own convention for marking a forwarded message,
  /// embedded directly in `formatted_body` rather than as a relation.
  bool get isForwarded {
    final content = event.content;
    if (content == null) return false;
    final relatesTo = content['m.relates_to'];
    if (relatesTo is Map && relatesTo['m.forward'] != null) return true;
    if (content.containsKey('io.element.forward') == true) return true;
    final formatted = event.formattedBody;
    return formatted != null && formatted.toLowerCase().contains('<tg-forward');
  }

  /// True when the message body contains the current user's full Matrix ID
  /// (e.g. '@alice:example.org') — i.e. this message mentions the logged-in
  /// user. Mentions inside the user's own outgoing messages are ignored, and
  /// the sender is never treated as mentioning themselves.
  bool get mentionsMe {
    final myId = BareChatBackend().userId;
    if (myId == null || myId.isEmpty) return false;
    if (outgoing || event.senderId == myId) return false;
    final hasFormatted =
        event.formattedBody != null && event.formattedBody!.isNotEmpty;
    final body = hasFormatted
        ? stripHtml(event.formattedBody!)
        : (event.body ?? '');
    return body.contains(myId);
  }

  /// True when the event is an encrypted message that could not be decrypted
  /// — the SDK delivered the ciphertext but no usable key. Visually
  /// distinguishable from "Unsupported message type" so the user knows this
  /// is a security/keys issue, not a feature gap (REQ-E2EE, e2ee-keys).
  ///
  /// ux-finding: this used to require `body.contains('Unable to decrypt')` —
  /// the body convention of the upstream dart-matrix SDK, which this app's
  /// Rust core does not follow. `timeline_event_to_json`/
  /// `raw_timeline_to_json` (native/barechat_core/src/lib.rs) deliver an
  /// undecrypted event as its RAW form: `event_type` stays `m.room.encrypted`
  /// and the megolm content carries `ciphertext` — no `body`, no `msgtype`
  /// (both serialize to empty strings in BCEvent). A *successfully*
  /// decrypted event arrives with its INNER type (m.room.message etc.) and
  /// populated fields, so `m.room.encrypted` + empty msgtype/body here can
  /// only be a decrypt failure. The old body-sniffing kept as a belt-and-
  /// braces alternative trigger.
  bool get isDecryptFailure {
    if (event.eventType != 'm.room.encrypted') return false;
    if (event.body?.contains('Unable to decrypt') == true) return true;
    final mt = event.messageType;
    final noMsgtype = mt == null || mt.isEmpty;
    final noBody = event.body == null || event.body!.isEmpty;
    return noMsgtype && noBody;
  }

  /// True when the event is neither a known msgtype nor a known event type —
  /// render a muted placeholder instead of the raw body.
  bool get isUnsupported {
    if (isDecryptFailure) return false;
    final mt = event.messageType;
    if (mt != null && mt.isNotEmpty && _knownMessageTypes.contains(mt)) {
      return false;
    }
    if (_knownEventTypes.contains(event.eventType)) return false;
    return true;
  }

  /// Human-readable label for the message type, shown as a muted header in
  /// the long-press context menu.
  String messageTypeLabel(BuildContext context) {
    final l10n = Localizations.of<L10n>(context, L10n);
    // REQ-CHAT-046/REQ-MISC-006: beacon events are their own top-level
    // event type, not an `m.room.message` msgtype (same shape as
    // `m.poll.start`), so they aren't reachable via the msgtype switch
    // below at all.
    if (beaconInfoEventTypes.contains(event.eventType))
      return l10n?.chatViewTypeLiveLocationShare ?? 'Live location share';
    if (beaconEventTypes.contains(event.eventType))
      return l10n?.chatViewTypeLiveLocationUpdate ?? 'Live location update';
    switch (event.messageType) {
      case 'm.text':
        return l10n?.chatViewTypeText ?? 'Text message';
      case 'm.emote':
        return l10n?.chatViewTypeEmote ?? 'Emote message';
      case 'm.notice':
        return l10n?.chatViewTypeNotice ?? 'Notice message';
      case 'm.image':
        return l10n?.chatViewTypeImage ?? 'Image';
      case 'm.file':
        return l10n?.chatViewTypeFile ?? 'File';
      case 'm.audio':
        return l10n?.voiceMessage ?? 'Voice message';
      case 'm.video':
        return l10n?.chatViewTypeVideo ?? 'Video';
      case 'm.location':
        return l10n?.location ?? 'Location';
      case 'm.sticker':
        return l10n?.stickerLabel ?? 'Sticker';
      default:
        return event.messageType ?? l10n?.chatViewTypeText ?? 'Text message';
    }
  }
}
