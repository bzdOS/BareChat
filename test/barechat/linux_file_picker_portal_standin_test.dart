// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// ignore_for_file: depend_on_referenced_packages
// Reason: dbus is pinned transitively by file_picker, which this test drives.

// A stand-in check of the real chooser, not part of CI: it needs a session
// bus with xdg-desktop-portal (+ the gtk backend), an accessibility bus and a
// display, so it runs only when BARECHAT_PORTAL_STANDIN=1 and STANDIN_PICKDIR
// names an existing directory. It opens the chooser through
// [LinuxFilePickerWithParent.buildOpenOptions] (the options the app sends),
// reads the chooser's AT-SPI tree five times and closes the request.

import 'dart:io' show Platform, Process;

import 'package:barechat/barechat/features/linux_file_picker.dart';
import 'package:dbus/dbus.dart';
import 'package:file_picker/file_picker.dart';
import 'package:file_picker/src/linux/filters.dart';
import 'package:file_picker/src/linux/xdp_filechooser.dart';
import 'package:file_picker/src/linux/xdp_request.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final enabled = Platform.environment['BARECHAT_PORTAL_STANDIN'] == '1';
  final folder = Platform.environment['STANDIN_PICKDIR'];

  test(
    'the portal chooser opens current_folder and its AT-SPI tree answers 5/5',
    () async {
      final client = DBusClient.session();
      final chooser = OrgFreedesktopPortalFileChooser(
        client,
        'org.freedesktop.portal.Desktop',
        path: DBusObjectPath('/org/freedesktop/portal/desktop'),
      );
      final options = LinuxFilePickerWithParent.buildOpenOptions(
        allowMultiple: false,
        filters: Filter(FileType.any, null).toDBusArray(),
        currentFolder: folder,
      );
      final replyPath = await chooser.callOpenFile('', 'standin', options);
      final request = OrgFreedesktopPortalRequest(
        client,
        'org.freedesktop.portal.Desktop',
        path: replyPath,
      );
      try {
        for (var i = 1; i <= 5; i++) {
          // No WL_SEMANTICS_TIMEOUT: the 20 s ceiling is this check's own.
          final read = await Process.run('timeout', <String>[
            '20',
            'python3',
            'tool/linux/wl_semantics.py',
            'tree',
            '--app-name',
            'xdg-desktop-portal-gtk',
          ]);
          final label = 'read $i/5';
          expect(read.exitCode, 0,
              reason: '$label: ${read.stdout}${read.stderr}');
          expect(read.stdout, contains('alpha.txt'),
              reason: '$label did not show the start folder');
          expect(read.stdout, contains('pickdir'),
              reason: '$label did not show the start folder name');
        }
      } finally {
        await request.callClose();
        await client.close();
      }
    },
    skip: enabled && folder != null
        ? false
        : 'set BARECHAT_PORTAL_STANDIN=1 and STANDIN_PICKDIR with a portal on the session bus',
  );
}
