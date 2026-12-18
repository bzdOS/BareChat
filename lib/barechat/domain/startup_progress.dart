/// purpose: Where the core is in startup, as the core reports it. The UI only
///   draws this; it never derives it.
class BCStartupProgress {
  /// One of `login`, `first_sync`, `probing`, `ready`.
  final String stage;
  final int roomsDone;
  final int roomsTotal;

  /// One of `idle`, `syncing`, `error`, `session_ended`.
  final String syncState;

  /// The last sync error while [syncState] is `error`, else empty.
  final String syncError;

  const BCStartupProgress(this.stage, this.roomsDone, this.roomsTotal,
      [this.syncState = 'idle', this.syncError = '']);

  /// Nothing known (library without the getter, or the call failed).
  static const none = BCStartupProgress('login', 0, 0);

  factory BCStartupProgress.fromJson(Map<String, dynamic> j) => BCStartupProgress(
        j['stage'] as String? ?? 'login',
        (j['rooms_done'] as num?)?.toInt() ?? 0,
        (j['rooms_total'] as num?)?.toInt() ?? 0,
        j['sync_state'] as String? ?? 'idle',
        j['sync_error'] as String? ?? '',
      );
}

/// purpose: Optional capability of a backend that can report startup progress.
abstract interface class StartupProgressSource {
  Future<BCStartupProgress> readStartupProgress();
}
