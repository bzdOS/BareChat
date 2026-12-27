// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
/// purpose: Sweeps orphaned temp files BareChat itself writes outside its
/// own managed caches (REQ-MEDIA-031, issue #2592: "temp files ... orphaning
/// in the system temp directory and consuming disk space").
///
/// Right now that's specifically the per-room notification-avatar JPEGs
/// sync_usecase.dart's `_avatarAttachmentPath()` writes to the system temp
/// dir for iOS/macOS's notification-attachment API (which needs a file
/// path, not raw bytes). Those are overwritten in place per room (not
/// accumulated per notification), so they don't grow unboundedly the way
/// the encrypted-media decrypt cache did before
/// `BareChatBackend.pruneMediaCache` — but they're never deleted either: a
/// room that's muted, left, or deleted keeps its avatar file in the shared
/// system temp directory forever otherwise.
import 'dart:io';

class TempCleanup {
  TempCleanup._();

  static final RegExp _avatarFileName = RegExp(r'^bc_avatar_-?\d+\.jpg$');

  static final RegExp _voiceFileName = RegExp(r'^voice_\d+\.(ogg|m4a)$');

  static final RegExp _openedDirName = RegExp(r'^bc_open(-[^/]*)?$');

  static Future<Directory>? _opened;
  static String? _openedParent;

  /// This run's directory for files handed to other programs, in [temporary]:
  /// made new by the system, open to its owner alone (the temporary directory
  /// is everyone's /tmp on Linux).
  static Future<Directory> openedDir(Directory temporary) async {
    final made = _opened;
    if (made != null && _openedParent == temporary.path) {
      final dir = await made;
      if (dir.existsSync()) return dir;
    }
    _openedParent = temporary.path;
    final making = _opened = _make(temporary);
    try {
      return await making;
    } catch (_) {
      // A failure is not a directory: the next file asks again.
      if (identical(_opened, making)) _opened = null;
      rethrow;
    }
  }

  /// The system may clear its caches while the app runs, [temporary] with them.
  static Future<Directory> _make(Directory temporary) async {
    await temporary.create(recursive: true);
    return _close(await temporary.createTemp('bc_open-'));
  }

  /// The new directory, closed to everyone but its owner: Dart makes it open
  /// to reading. On a phone and on Windows the temporary directory is the
  /// app's or the user's own.
  static Directory _close(Directory dir) {
    if (Platform.isLinux || Platform.isMacOS) {
      final done = Process.runSync('chmod', ['700', dir.path]);
      if (done.exitCode != 0) {
        dir.deleteSync();
        throw FileSystemException('cannot close the directory', dir.path);
      }
    }
    return dir;
  }

  /// Removes this run's directory: what it holds belongs to the session.
  static Future<void> forgetOpened() async {
    final made = _opened;
    _opened = null;
    try {
      (await made)?.deleteSync(recursive: true);
    } catch (_) {}
  }

  /// Removes the directories earlier runs left in [temporary]. Another user's
  /// cannot be removed and is left. Returns the count.
  static Future<int> pruneOpened(Directory temporary) async {
    var removed = 0;
    try {
      final current = (await _opened)?.path;
      await for (final entity in temporary.list(followLinks: false)) {
        if (entity is! Directory || entity.path == current) continue;
        final name = entity.path.substring(
          entity.path.lastIndexOf(Platform.pathSeparator) + 1,
        );
        if (!_openedDirName.hasMatch(name)) continue;
        try {
          await entity.delete(recursive: true);
          removed++;
        } catch (_) {}
      }
    } catch (_) {}
    return removed;
  }

  /// Deletes `voice_<ts>.ogg|m4a` recordings directly in [dir] older than
  /// [maxAge] (default 24 h). Touches nothing else. Dart's FileStat has no
  /// owner uid, so files of other users in a shared /tmp cannot be told apart
  /// by owner; the narrow name pattern plus the failing delete (permission
  /// denied on foreign files in a sticky /tmp, swallowed) is the guard. Returns the count.
  static Future<int> pruneVoiceTemp(
    Directory dir, {
    Duration maxAge = const Duration(hours: 24),
  }) async {
    var removed = 0;
    try {
      final cutoff = DateTime.now().subtract(maxAge);
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.isEmpty
            ? ''
            : entity.uri.pathSegments.last;
        if (!_voiceFileName.hasMatch(name)) continue;
        try {
          if ((await entity.stat()).modified.isBefore(cutoff)) {
            await entity.delete();
            removed++;
          }
        } catch (_) {}
      }
    } catch (_) {}
    return removed;
  }

  /// Deletes any `bc_avatar_<hash>.jpg` file in [dir] whose last-modified
  /// time is older than [maxAge]. Returns the number of files removed.
  /// Best-effort: a failure to list, stat, or delete is swallowed rather
  /// than thrown — this is opportunistic maintenance, not something a
  /// caller should have to handle failing.
  static Future<int> pruneNotificationAvatars(
    Directory dir, {
    Duration maxAge = const Duration(days: 7),
  }) async {
    var removed = 0;
    try {
      final cutoff = DateTime.now().subtract(maxAge);
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.isEmpty
            ? ''
            : entity.uri.pathSegments.last;
        if (!_avatarFileName.hasMatch(name)) continue;
        try {
          final stat = await entity.stat();
          if (stat.modified.isBefore(cutoff)) {
            await entity.delete();
            removed++;
          }
        } catch (_) {
          // Skip files we can't stat/delete (permissions, race with
          // another process writing it) — best effort.
        }
      }
    } catch (_) {
      // dir.list() itself failing (doesn't exist, no permission) is fine —
      // there's nothing to prune.
    }
    return removed;
  }
}
