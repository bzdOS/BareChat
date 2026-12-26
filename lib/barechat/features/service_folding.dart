// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_FOLD_SERVICE_EVENTS
/// purpose: Keep service lines from piling up. The events a room begins with
///   (from its creation on, by its creator, up to the first thing that is not
///   a state event) read as two lines: the room was created, encryption was
///   turned on. Elsewhere neighbours that read the same become one.
/// input: the events to show, newest first.
/// output: the same list without the folded ones; of equal neighbours the
///   newest stays.
/// sideEffects: none (pure).
// END_FOLD_SERVICE_EVENTS
import 'package:barechat/barechat/domain/models.dart';

List<BCEvent> foldServiceEvents(List<BCEvent> newestFirst) {
  final folded = <BCEvent>{};
  for (var i = newestFirst.length - 1; i >= 0; i--) {
    final create = newestFirst[i];
    if (create.eventType != 'm.room.create' || !create.isServiceEvent) continue;
    for (var j = i - 1; j >= 0; j--) {
      final e = newestFirst[j];
      if (!e.isServiceEvent || e.senderId != create.senderId) break;
      if (!e.startsEncryption) folded.add(e);
    }
    break;
  }
  final out = <BCEvent>[];
  for (final e in newestFirst) {
    if (folded.contains(e)) continue;
    final newer = out.isEmpty ? null : out.last;
    if (e.isServiceEvent &&
        newer != null &&
        newer.isServiceEvent &&
        newer.serviceKind == e.serviceKind) {
      continue;
    }
    out.add(e);
  }
  return out;
}
