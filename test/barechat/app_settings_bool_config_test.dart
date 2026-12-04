// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:barechat/config/setting_keys.dart';

// AppSettings.init caches its store for the whole process, so everything is
// checked against one config.json read.
void main() {
  test('config.json bool is copied for a bool setting; a wrong-typed value '
      'for a key is ignored without throwing', () async {
    SharedPreferences.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('bc_cfg_');
    final oldCwd = Directory.current;
    try {
      File('${dir.path}/config.json').writeAsStringSync(
        '{"coreLogOverlay": true, "applicationName": true, '
        '"colorSchemeSeedInt": "red"}',
      );
      Directory.current = dir;
      await AppSettings.init();
    } finally {
      Directory.current = oldCwd;
      dir.deleteSync(recursive: true);
    }
    expect(AppSettings.coreLogOverlay.value, isTrue);
    expect(AppSettings.applicationName.value, 'BareChat');
    expect(AppSettings.colorSchemeSeedInt.value, 0xFF5625BA);
  });
}
