// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// purpose: How syncing is going, as the core reports it. The UI only draws
///   this; it never derives it.
class BCSyncState {
  /// One of `idle`, `connecting`, `synced`, `failing`.
  final String phase;

  /// Unix ms of the last successful sync answer; 0 until there was one.
  final int lastOkMs;

  /// One of `none`, `network`, `server`, `auth`.
  final String lastErrorKind;
  final int consecutiveFailures;

  /// The server ended the session for good.
  final bool sessionEnded;

  const BCSyncState({
    this.phase = 'idle',
    this.lastOkMs = 0,
    this.lastErrorKind = 'none',
    this.consecutiveFailures = 0,
    this.sessionEnded = false,
  });

  /// Nothing known (library without the getter, or the call failed).
  static const none = BCSyncState();

  /// True once the core has seen a successful sync answer.
  bool get hasSynced => lastOkMs > 0;

  factory BCSyncState.fromJson(Map<String, dynamic> j) => BCSyncState(
        phase: j['phase'] as String? ?? 'idle',
        lastOkMs: (j['last_ok_ms'] as num?)?.toInt() ?? 0,
        lastErrorKind: j['last_error_kind'] as String? ?? 'none',
        consecutiveFailures: (j['consecutive_failures'] as num?)?.toInt() ?? 0,
        sessionEnded: j['session_ended'] as bool? ?? false,
      );
}

/// purpose: Optional capability of a backend that can report the core's sync
///   state. A pure read; safe to call after every poll.
abstract interface class SyncStateSource {
  BCSyncState readSyncState();
}
