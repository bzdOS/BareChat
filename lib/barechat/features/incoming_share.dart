// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// MODULE: incoming_share
// PURPOSE: what the OS share sheet hands over: whether a path may be read (the
//   platform side checks it too; this is the last look before the bytes are
//   read and uploaded), and how long the Android copies of a transfer live.
// END_AI_HEADER

import 'dart:io';

import 'package:barechat/barechat/app/app_dirs.dart';
import 'package:flutter/foundation.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

/// The path to read for a shared file, links and dots resolved. Throws for
/// anything that is not an existing regular file by an absolute path, for a
/// path under /proc or /dev, and for one into the app's own directories other
/// than where a share is put: the Android copies (`shared_in` under the cache)
/// and the iOS inbox.
Future<String> readableSharedPath(String path) async {
  if (!File(path).isAbsolute) throw const FileSystemException('not readable');
  String resolved(String p) {
    try {
      return Directory(p).resolveSymbolicLinksSync();
    } on FileSystemException {
      return p;
    }
  }

  final real = File(path).resolveSymbolicLinksSync();
  bool system(String p) => p.startsWith('/proc/') || p.startsWith('/dev/');
  // A pipe or a device never ends; asking for the type does not open it.
  if (system(path) ||
      system(real) ||
      FileSystemEntity.typeSync(real) != FileSystemEntityType.file) {
    throw const FileSystemException('not readable');
  }
  final temporary = (await AppDirs.temporary()).path;
  final documents = (await AppDirs.documents()).path;
  bool under(String root) => real.startsWith('${resolved(root)}/');
  // The documents directory's parent is the app's container on Android and
  // iOS, and on Android it is named after the package, as are the app's
  // directories on a shared volume.
  final container = Directory(documents).parent.path;
  final name = container.substring(container.lastIndexOf('/') + 1);
  if (RegExp('/Android/(data|obb|media)/${RegExp.escape(name)}/').hasMatch(real)) {
    throw const FileSystemException('not readable');
  }
  if (under(container) &&
      !under('$temporary/shared_in') &&
      !under('$documents/Inbox')) {
    throw const FileSystemException('not readable');
  }
  return real;
}

/// Whether a share is text to send as written. A value naming a copy made of a
/// transferred file is that file, whatever type came with it: its path is
/// never sent as a message.
bool isSharedText(SharedMediaFile file) {
  if (file.type != SharedMediaType.text && file.type != SharedMediaType.url) {
    return false;
  }
  final value = file.path;
  return !(value.startsWith('/') &&
      !value.contains('\n') &&
      value.contains('/shared_in/'));
}

// START_SHARED_COPIES
/// purpose: the Android side copies each shared file, and its thumbnail, into a
///   directory of its own under `shared_in`. It lives while the transfer is
///   unfinished: [holdShare] when it arrives, [releaseShare] when its page has
///   sent it or is closed. What a killed process left is removed when a share
///   arrives with no other unfinished.
final Set<String> _held = <String>{};

/// Replaced by tests.
@visibleForTesting
DateTime Function() shareClock = DateTime.now;

/// The platform side may be writing the next transfer already.
const Duration _stillArriving = Duration(minutes: 1);

Future<String> _copiesRoot() async => Directory(
  '${(await AppDirs.temporary()).path}/shared_in',
).resolveSymbolicLinksSync();

Set<String> _copyDirs(String root, List<SharedMediaFile> files) {
  final dirs = <String>{};
  for (final file in files) {
    if (isSharedText(file)) continue;
    for (final path in [file.path, ?file.thumbnail]) {
      try {
        final dir = File(path).parent.resolveSymbolicLinksSync();
        if (Directory(dir).parent.path == root) dirs.add(dir);
      } on FileSystemException {
        // not there, so nothing to keep
      }
    }
  }
  return dirs;
}

Future<void> holdShare(List<SharedMediaFile> files) async {
  try {
    final root = await _copiesRoot();
    final idle = _held.isEmpty;
    _held.addAll(_copyDirs(root, files));
    if (!idle) return;
    final before = shareClock().subtract(_stillArriving);
    for (final entry in Directory(root).listSync(followLinks: false)) {
      if (_held.contains(entry.path)) continue;
      final written = [
        entry,
        if (entry is Directory) ...entry.listSync(followLinks: false),
      ].any((e) => e.statSync().modified.isAfter(before));
      if (!written) entry.deleteSync(recursive: true);
    }
  } catch (e) {
    // tidying up never stands in the way of the share itself
    debugPrint('shared copies not tidied: $e');
  }
}

Future<void> releaseShare(List<SharedMediaFile> files) async {
  try {
    final dirs = _copyDirs(await _copiesRoot(), files);
    _held.removeAll(dirs);
    for (final dir in dirs) {
      Directory(dir).deleteSync(recursive: true);
    }
  } catch (e) {
    debugPrint('shared copies not removed: $e');
  }
}
// END_SHARED_COPIES
