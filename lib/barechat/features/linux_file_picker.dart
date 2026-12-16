// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_LINUX_FILE_PICKER
/// purpose: Open the desktop portal's file chooser as a child of the app
/// window and tell it where to start.
/// intent: The chooser is constrained to the app window through
/// `parent_window` (X11 window id), and `current_folder` opens it in a known
/// directory instead of Recent: the portal reads that option as a
/// NUL-terminated byte array (`ay`), and without the trailing NUL the GTK
/// chooser silently ignores it and loads Recent, the expensive start view.
/// END_LINUX_FILE_PICKER

// ignore_for_file: implementation_imports, depend_on_referenced_packages
// Reason: the Linux portal picker reuses file_picker's internal Linux
// helpers (filters, xdg request/chooser) which the package does not export,
// and talks D-Bus through dbus, which file_picker already pins transitively.

import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io' show Directory, File, FileSystemEntity, Platform;
import 'dart:typed_data' show Uint8List;

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:file_picker/file_picker.dart';
import 'package:file_picker/src/linux/filters.dart';
import 'package:file_picker/src/linux/xdp_filechooser.dart';
import 'package:file_picker/src/linux/xdp_request.dart';
import 'package:file_picker/src/utils.dart';

import 'window_handle.dart';

/// A Linux file picker that hands the app's window handle to
/// xdg-desktop-portal as `parent_window`, so the portal's chooser dialog is
/// constrained to (and transient to) the app window instead of opening as an
/// oversized standalone window. Falls back to file_picker's default when no
/// handle is available.
class LinuxFilePickerWithParent {
  LinuxFilePickerWithParent._();

  static DBusClient? _client;
  static OrgFreedesktopPortalFileChooser? _chooser;

  static void _ensure() {
    _client ??= DBusClient.session();
    _chooser ??= OrgFreedesktopPortalFileChooser(
      _client!, 'org.freedesktop.portal.Desktop',
      path: DBusObjectPath('/org/freedesktop/portal/desktop'),
    );
  }

  /// Tests have no session bus or portal, so they swap the portal call for a
  /// fake [FilePicker] here (the same fakes they already install as
  /// `FilePicker.platform`). Null in production.
  @visibleForTesting
  static FilePicker? debugPickerOverride;

  /// The folder the chooser opens in: the folder of the last pick, else the
  /// user's home. Kept for the life of the process.
  static String? _lastFolder;

  static String _startFolder() {
    final last = _lastFolder;
    if (last != null && last.isNotEmpty) return last;
    final home = Platform.environment['HOME'];
    if (home != null && home.isNotEmpty) return home;
    return Directory.current.path;
  }

  // START_LINUX_FILE_PICKER_OPTIONS
  /// purpose: Build the portal `OpenFile` options: the start folder and a
  /// request token that is unique per call.
  /// intent: `current_folder` is `ay` and must end with a NUL byte: the same
  /// path without it is silently ignored by the GTK chooser (measured on a
  /// headless stand-in: with NUL 40/40 reads opened the given directory,
  /// without it 27/27 stayed on Recent). `handle_token` names the Request
  /// object the portal creates, so it must be unique per call: two `OpenFile`
  /// calls from one sender with one token collide on the same Request path.
  /// Kept separate from the D-Bus call so a unit test can check both without
  /// a portal.
  @visibleForTesting
  static Map<String, DBusValue> buildOpenOptions({
    required bool allowMultiple,
    required DBusValue filters,
    String? currentFolder,
  }) {
    final folder = currentFolder ?? _startFolder();
    return <String, DBusValue>{
      'handle_token': DBusString(nextHandleToken()),
      'multiple': DBusBoolean(allowMultiple),
      'modal': DBusBoolean(true),
      'filters': filters,
      if (folder.isNotEmpty) 'current_folder': currentFolderValue(folder),
    };
  }

  /// Sequence behind `handle_token`: the portal accepts only letters, digits
  /// and underscores there, and a token is never handed out twice.
  static int _handleTokenSeq = 0;

  /// The next portal-valid `handle_token`, unique for this process (the
  /// portal's Request path is per sender, so a per-process sequence is
  /// enough). Increment and read happen without an await between them.
  @visibleForTesting
  static String nextHandleToken() => 'barechat_picker_${++_handleTokenSeq}';

  /// `current_folder` as the portal expects it: the UTF-8 path plus a NUL.
  @visibleForTesting
  static DBusValue currentFolderValue(String path) =>
      DBusArray.byte(Uint8List.fromList(<int>[...utf8.encode(path), 0]));
  // END_LINUX_FILE_PICKER_OPTIONS

  static Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    bool allowMultiple = false,
    bool withData = false,
  }) async {
    final override = debugPickerOverride;
    if (override != null) {
      return override.pickFiles(
        dialogTitle: dialogTitle,
        type: type,
        allowedExtensions: allowedExtensions,
        allowMultiple: allowMultiple,
        withData: withData,
      );
    }
    _ensure();
    final parentWindow = await WindowHandle.getLinuxParentWindow() ?? '';
    final filter = Filter(type, allowedExtensions);
    final xdpOption = buildOpenOptions(
      allowMultiple: allowMultiple,
      filters: filter.toDBusArray(),
    );
    final replyPath = await _chooser!.callOpenFile(
      parentWindow,
      dialogTitle ?? 'flutter picker',
      xdpOption,
    );

    final request = OrgFreedesktopPortalRequest(
      _client!, 'org.freedesktop.portal.Desktop',
      path: replyPath,
    );

    final uriPaths = <Uri>[];
    await for (final response in request.response) {
      if (response.response != 0) {
        return null;
      }
      final result = response.results;
      uriPaths.addAll(
        (result['uris']?.asArray() ?? [])
            .map((d) => Uri.parse(d.asString())),
      );
      break;
    }

    final filePaths = uriPaths.map((u) => u.toFilePath()).toList();
    if (filePaths.isNotEmpty) {
      final first = filePaths.first;
      _lastFolder = FileSystemEntity.isDirectorySync(first)
          ? first
          : File(first).parent.path;
    }
    final platformFiles = await filePathsToPlatformFiles(
      filePaths,
      false,
      withData,
    );
    return FilePickerResult(platformFiles);
  }
}
