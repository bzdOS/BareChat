// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// purpose: The core's session view (route, status kind, end reason, whether
///   the account stays on the device), as `barechat_sync_state` reports it
///   under `session`. The UI draws and acts on it; it never derives it.
class BCSessionView {
  /// One of `sign_in`, `chats`, `loading`.
  final String route;

  /// One of `loading`, `synced`, `failing`, `ended`.
  final String statusKind;

  /// `kind` of the end reason (`unknown_token`, `logged_out_elsewhere`,
  /// `user_logout`, `store_wiped`); null while the session is not ended.
  final String? endedReason;

  /// True for a soft logout: the account stays on the device and the user
  /// signs in again. False when the account must be removed.
  final bool keepAccount;

  const BCSessionView({
    this.route = 'loading',
    this.statusKind = 'loading',
    this.endedReason,
    this.keepAccount = false,
  });

  bool get ended => statusKind == 'ended';

  factory BCSessionView.fromJson(Map<String, dynamic> j) {
    final status = j['status'];
    final reason = j['ended_reason'];
    return BCSessionView(
      route: j['route'] as String? ?? 'loading',
      statusKind: status is Map ? (status['kind'] as String? ?? 'loading') : 'loading',
      endedReason: reason is Map ? reason['kind'] as String? : null,
      keepAccount: j['keep_account'] as bool? ?? false,
    );
  }
}

/// purpose: A session end the core reported, carrying whether the account
///   stays (soft logout) or goes (hard end). Decided by the core only.
class BCSessionEnd {
  final bool keepAccount;
  final String? reason;
  const BCSessionEnd({required this.keepAccount, this.reason});
  const BCSessionEnd.hard({this.reason}) : keepAccount = false;
}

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

  /// The core's session view; null when the library predates it.
  final BCSessionView? session;

  const BCSyncState({
    this.phase = 'idle',
    this.lastOkMs = 0,
    this.lastErrorKind = 'none',
    this.consecutiveFailures = 0,
    this.sessionEnded = false,
    this.session,
  });

  /// Nothing known (library without the getter, or the call failed).
  static const none = BCSyncState();

  /// True once the core has seen a successful sync answer.
  bool get hasSynced => lastOkMs > 0;

  /// The session is over, hard or soft, as the core says.
  bool get sessionOver => sessionEnded || (session?.ended ?? false);

  /// The end to act on, or null while the session lives. A library without
  /// the session view only has the legacy hard flag.
  BCSessionEnd? get sessionEnd {
    if (!sessionOver) return null;
    final v = session;
    if (v == null || !v.ended) return const BCSessionEnd.hard();
    return BCSessionEnd(keepAccount: v.keepAccount, reason: v.endedReason);
  }

  factory BCSyncState.fromJson(Map<String, dynamic> j) => BCSyncState(
        phase: j['phase'] as String? ?? 'idle',
        lastOkMs: (j['last_ok_ms'] as num?)?.toInt() ?? 0,
        lastErrorKind: j['last_error_kind'] as String? ?? 'none',
        consecutiveFailures: (j['consecutive_failures'] as num?)?.toInt() ?? 0,
        sessionEnded: j['session_ended'] as bool? ?? false,
        session: j['session'] is Map
            ? BCSessionView.fromJson(Map<String, dynamic>.from(j['session'] as Map))
            : null,
      );
}

/// purpose: Optional capability of a backend that can report the core's sync
///   state. A pure read; safe to call after every poll.
abstract interface class SyncStateSource {
  Future<BCSyncState> readSyncState();
}
