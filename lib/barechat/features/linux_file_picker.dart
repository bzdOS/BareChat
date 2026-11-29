// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// ignore_for_file: implementation_imports, depend_on_referenced_packages
// Reason: the Linux portal picker reuses file_picker's internal Linux
// helpers (filters, xdg request/chooser) which the package does not export,
// and talks D-Bus through dbus, which file_picker already pins transitively.

import 'dart:async';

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
    final xdpOption = <String, DBusValue>{
      'handle_token': DBusString('flutter_picker'),
      'multiple': DBusBoolean(allowMultiple),
      'modal': DBusBoolean(true),
      'filters': filter.toDBusArray(),
    };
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
    final platformFiles = await filePathsToPlatformFiles(
      filePaths,
      false,
      withData,
    );
    return FilePickerResult(platformFiles);
  }
}
