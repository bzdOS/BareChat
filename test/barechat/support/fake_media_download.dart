// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

import 'package:barechat/barechat/app/app_dirs.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Temporary extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Temporary(this.root);
  final String root;

  @override
  Future<String?> getTemporaryPath() async => root;

  @override
  Future<String?> getDownloadsPath() async => root;

  @override
  Future<String?> getApplicationDocumentsPath() async => root;
}

/// A backend that only downloads, into a temporary directory of its own.
class FakeMediaDownload implements MatrixBackend {
  FakeMediaDownload() {
    final root = Directory.systemTemp.createTempSync('media_download_');
    temporary = root.path;
    final before = PathProviderPlatform.instance;
    AppDirs.forget();
    PathProviderPlatform.instance = _Temporary(root.path);
    BareChatBackend.injectTestBackend(this);
    addTearDown(() {
      BareChatBackend.resetBackend();
      PathProviderPlatform.instance = before;
      AppDirs.forget();
      root.deleteSync(recursive: true);
    });
  }

  @override
  String? get userId => null;

  /// Where the app's temporary files, documents and downloads are.
  late final String temporary;

  /// The mxc addresses asked for.
  final List<Object?> asked = [];

  /// Answered as an error when set.
  String? failure;

  @override
  Future<Map<String, dynamic>> downloadMedia(
    Map<String, dynamic> request,
  ) async {
    asked.add(request['mxc']);
    if (failure != null) return {'error': failure};
    File(request['dest'] as String).writeAsStringSync('media');
    return {'path': request['dest']};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
