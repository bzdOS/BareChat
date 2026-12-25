// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_ENCRYPTION_BOUNDARY
/// purpose: Which loaded events are from before the room was encrypted. The
///   place is that of the room's first encryption state event in the server's
///   order; no sender's clock is read.
/// input: the loaded events, newest first.
/// output: [isBefore] per event; [none] when the place is not known: the event
///   is not loaded, or something encrypted is older than it, so it is not the
///   first.
/// sideEffects: none (pure).
// END_ENCRYPTION_BOUNDARY
import 'package:barechat/barechat/domain/models.dart';

class EncryptionBoundary {
  const EncryptionBoundary._(this._before, this.hasPlainBefore);

  static const none = EncryptionBoundary._(<String>{}, false);

  final Set<String> _before;

  /// True when a message in clear is among the earlier events.
  final bool hasPlainBefore;

  factory EncryptionBoundary.of(List<BCEvent> newestFirst) {
    for (var i = newestFirst.length - 1; i >= 0; i--) {
      final e = newestFirst[i];
      if (e.startsEncryption) {
        final older = newestFirst.sublist(i + 1);
        return EncryptionBoundary._({
          for (final o in older) o.id,
        }, older.any((o) => o.arrivedPlain));
      }
      if (e.wasEncrypted ||
          e.utdReason != null ||
          e.eventType == 'm.room.encrypted') {
        break;
      }
    }
    return none;
  }

  bool isBefore(BCEvent e) => _before.contains(e.id);

  /// True when the line "messages above are not encrypted" goes between two
  /// neighbouring rows.
  bool divides(BCEvent? older, BCEvent newer) =>
      older != null && hasPlainBefore && isBefore(older) && !isBefore(newer);
}
