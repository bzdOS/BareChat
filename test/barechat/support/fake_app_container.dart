// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

import 'package:barechat/barechat/app/app_dirs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// The app's directories under [root]/app, laid out as on Android.
class _Container extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Container(this.app);
  final String app;

  @override
  Future<String?> getApplicationDocumentsPath() async => '$app/app_flutter';

  @override
  Future<String?> getTemporaryPath() async => '$app/cache';
}

/// A directory for a test that reads shared files: the system's temporary one,
/// except where that is under /dev, which the app never reads.
Directory shareTestDir(String prefix) {
  final temp = Directory.systemTemp.path.startsWith('/dev/')
      ? Directory('/tmp')
      : Directory.systemTemp;
  return temp.createTempSync(prefix);
}

/// Returns the container, `[root]/app`.
String fakeAppContainer(Directory root) {
  final app = '${root.path}/app';
  for (final d in ['app_flutter', 'cache/shared_in', 'files']) {
    Directory('$app/$d').createSync(recursive: true);
  }
  final before = PathProviderPlatform.instance;
  AppDirs.forget();
  PathProviderPlatform.instance = _Container(app);
  addTearDown(() {
    PathProviderPlatform.instance = before;
    AppDirs.forget();
  });
  return app;
}
