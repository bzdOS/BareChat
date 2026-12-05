// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:io';

import 'package:barechat/barechat/features/download_history.dart';
import 'package:barechat/barechat/features/image_download.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.dirPath);
  final String dirPath;
  @override
  Future<String?> getApplicationDocumentsPath() async => dirPath;
  @override
  Future<String?> getDownloadsPath() async => dirPath;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('im.barechat/public_downloads');
  late Directory tmp;
  late File src;
  final calls = <MethodCall>[];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    tmp = Directory.systemTemp.createTempSync('bc_android_save');
    src = File('${tmp.path}/src.bin')..writeAsBytesSync([1, 2, 3]);
    Directory('${tmp.path}/app').createSync();
    PathProviderPlatform.instance = _FakePathProvider('${tmp.path}/app');
    debugIsAndroidOverride = true;
    calls.clear();
  });

  tearDown(() {
    debugIsAndroidOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    tmp.deleteSync(recursive: true);
  });

  test('Android saves through the public Downloads channel and records its path',
      () async {
    const shown = '/storage/emulated/0/Download/BareChat/report (1).pdf';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return shown;
    });
    final got = await saveLocalFileToDisk(src.path, suggestedName: 'report.pdf');
    expect(got, shown);
    expect(calls.single.method, 'saveFile');
    expect(calls.single.arguments, {
      'path': src.path,
      'name': 'report.pdf',
      'mime': 'application/pdf',
    });
    final hist = await DownloadHistory.list();
    expect(hist.single.path, shown);
    expect(hist.single.filename, 'report (1).pdf');
    expect(Directory('${tmp.path}/app').listSync(), isEmpty);
  });

  test('channel failure falls back to the app downloads dir', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      throw PlatformException(code: 'save_failed');
    });
    final got = await saveLocalFileToDisk(src.path, suggestedName: 'report.pdf');
    expect(calls, hasLength(1));
    expect(got, '${tmp.path}/app/report.pdf');
    expect(File(got).readAsBytesSync(), [1, 2, 3]);
    expect((await DownloadHistory.list()).single.path, got);
  });

  test('other platforms do not touch the channel', () async {
    debugIsAndroidOverride = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return 'x';
    });
    final got = await saveLocalFileToDisk(src.path, suggestedName: 'a.txt');
    expect(calls, isEmpty);
    expect(got, '${tmp.path}/app/a.txt');
  });
}
