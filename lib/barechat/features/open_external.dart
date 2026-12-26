// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// MODULE: open_external
// PURPOSE: the one way out of the app for what came with a message. A web page
//   is http or https; media is fetched by the core by its mxc address and the
//   local file is opened; a place is built from parsed numbers. No string of an
//   event is handed to the system as an address.
// END_AI_HEADER

import 'dart:io';

import 'package:barechat/barechat/app/app_dirs.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/features/download_history.dart';
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/features/image_download.dart';
import 'package:barechat/barechat/features/safe_file_name.dart';
import 'package:barechat/barechat/features/temp_cleanup.dart';
import 'package:url_launcher/url_launcher.dart';

/// [text] as a web page address: http or https with a host. Null otherwise.
Uri? webAddress(String? text) {
  final uri = Uri.tryParse(text?.trim() ?? '');
  if (uri == null || uri.host.isEmpty) return null;
  return uri.isScheme('http') || uri.isScheme('https') ? uri : null;
}

/// Hands [uri] to the system, outside the app; false when nothing took it.
/// canLaunchUrl is not asked first: Android 11 and later answers no for every
/// address whose kind the manifest does not list.
Future<bool> openOutside(Uri uri) async {
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}

/// Opens a web page named by a message; false when it is not one.
Future<bool> openWebAddress(String? text) async {
  final uri = webAddress(text);
  return uri != null && await openOutside(uri);
}

/// The mail client for a bare address: nothing but the address goes with it.
Future<bool> openMailAddress(String address) =>
    openOutside(Uri(scheme: 'mailto', path: address));

/// The system's map application at a place given as numbers.
Future<bool> openMapPosition(double lat, double lon) =>
    openOutside(Uri.parse('geo:$lat,$lon'));

/// What became of a request to open a message's media.
enum MediaOpening { opened, notFetched, noProgram, notOpenable }

/// The media of a message as a local file: an encrypted attachment decrypted,
/// a plain one fetched by the core. Null when it cannot be had, which includes
/// every address that is not mxc.
Future<String?> _localCopy(
  String eventId,
  Map<String, dynamic>? content,
  String name,
) async {
  try {
    final file = content?['file'];
    if (file is Map) {
      // the core names the working copy after the address, with no extension
      return await EncryptedMediaCache.resolve(
        eventId,
        file.cast<String, dynamic>(),
      );
    }
    return await _fetched(content?['url']?.toString() ?? '', name);
  } catch (_) {
    return null;
  }
}

/// Opens the media of a message with the system's program for it. A file of a
/// kind the system could run is neither fetched nor renamed: it is for saving.
Future<MediaOpening> openEventMedia(
  String eventId,
  Map<String, dynamic>? content, {
  String? name,
}) async {
  final info = content?['info'];
  final opening = openingName(
    sentFileName(content, name) ?? '',
    info is Map ? info['mimetype']?.toString() : null,
    msgtype: content?['msgtype']?.toString(),
  );
  if (opening == null) return MediaOpening.notOpenable;
  var path = await _localCopy(eventId, content, opening);
  if (path == null) return MediaOpening.notFetched;
  // the core's decrypted copy has no extension: the system would go by the
  // contents and not by the name that was checked
  if (content?['file'] is Map) {
    try {
      path = await _named(path, opening);
    } on FileSystemException {
      return MediaOpening.notFetched;
    }
  }
  return await _openFile(path) ? MediaOpening.opened : MediaOpening.noProgram;
}

/// Saves the media of a message under the name it was sent with and returns
/// where. Throws when it cannot be had or written.
Future<String> saveEventMedia(
  String eventId,
  Map<String, dynamic>? content, {
  String? name,
  String extensionHint = '',
}) async {
  final path = await _localCopy(
    eventId,
    content,
    safeFileName(sentFileName(content, name) ?? ''),
  );
  if (path == null) throw const FileSystemException('download failed');
  return saveLocalFileToDisk(
    path,
    suggestedName: sentFileName(content, name),
    extensionHint: extensionHint,
  );
}

/// Shows the folder holding [path] where the system can; the phones cannot.
Future<bool> showFolderOf(String path) async {
  if (Platform.isAndroid || Platform.isIOS) return false;
  return openOutside(Uri.directory(File(path).parent.path));
}

/// The phones take a file only through their own file-opening service.
Future<bool> _openFile(String path) async {
  if (Platform.isAndroid || Platform.isIOS) return DownloadHistory.open(path);
  return openOutside(Uri.file(path));
}

/// What this run has already downloaded or copied, by source and name.
final Map<String, String> _have = {};

/// The copy made under [key] earlier in this run, while it is still there.
String? _kept(String key, Directory root) {
  final known = _have[key];
  return known != null &&
          known.startsWith('${root.path}/') &&
          File(known).existsSync()
      ? known
      : null;
}

/// [source] under [name] among the files handed to other programs, which go
/// with the run.
Future<String> _named(String source, String name) async {
  final root = await TempCleanup.openedDir(await AppDirs.temporary());
  final key = '$source $name';
  final known = _kept(key, root);
  if (known != null) return known;
  final dest = '${(await root.createTemp('m')).path}/$name';
  await File(source).copy(dest);
  return _have[key] = dest;
}

Future<String?> _fetched(String mxc, String name) async {
  final checked = resolveMxcUrl(mxc, homeserver: 'https://x', userId: null);
  if (checked.isEmpty) return null;
  final root = await TempCleanup.openedDir(await AppDirs.temporary());
  final known = _kept('$mxc $name', root);
  if (known != null) return known;
  final dest = '${(await root.createTemp('m')).path}/$name';
  final answer = await BareChatBackend().downloadMedia({
    'mxc': mxc,
    'dest': dest,
  });
  if (answer['error'] != null) return null;
  return _have['$mxc $name'] = dest;
}
