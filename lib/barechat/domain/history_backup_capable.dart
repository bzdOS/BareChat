// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// purpose: Optional capability of a backend that can create the server-side
/// history backup (secret storage plus key backup) for an account that has
/// none. Kept apart from MatrixBackend so test doubles of that interface
/// need not implement it.
abstract interface class HistoryBackupCapable {
  /// Core JSON: `state` is `created` (then `recovery_key` is present, once),
  /// `enabled`, `needs_recovery_key` (a backup exists but this device lacks
  /// its secrets) or `unknown`; a core failure throws.
  Future<Map<String, dynamic>> ensureHistoryBackup();

  /// For an account whose backup exists but whose recovery key nobody holds:
  /// deletes the old server backup (history only it held is lost) and creates
  /// a new backup with a NEW recovery key. Core JSON: `state` is `created`
  /// (then `recovery_key` is present, once) or `error` (with `error_kind`);
  /// an empty core answer throws.
  Future<Map<String, dynamic>> resetHistoryBackup();
}
