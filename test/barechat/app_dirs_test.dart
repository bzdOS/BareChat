// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Without the xdg-user-dir program path_provider has no documents and no
// downloads directory, and the app stopped on its start-up error screen.
import 'dart:io';

import 'package:barechat/barechat/app/app_dirs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

/// What path_provider answers: null is what it says when the program is missing.
class _Paths extends PathProviderPlatform {
  _Paths(this.documents, this.downloads, {this.temporary});
  final String? documents;
  final String? downloads;
  final String? temporary;

  @override
  Future<String?> getTemporaryPath() async => temporary;

  @override
  Future<String?> getApplicationDocumentsPath() async => documents;

  @override
  Future<String?> getDownloadsPath() async => downloads;
}

void main() {
  late Directory home;
  late PathProviderPlatform real;

  setUp(() {
    real = PathProviderPlatform.instance;
    home = Directory.systemTemp.createTempSync('app_dirs');
    AppDirs.forget();
  });
  tearDown(() {
    PathProviderPlatform.instance = real;
    AppDirs.forget();
    home.deleteSync(recursive: true);
  });

  void system({String? documents, String? downloads}) {
    PathProviderPlatform.instance = _Paths(documents, downloads);
    AppDirs.environment = {'HOME': home.path};
  }

  void userDirs(String text) => File('${home.path}/.config/user-dirs.dirs')
    ..createSync(recursive: true)
    ..writeAsStringSync(text);

  test('no program: the directories of user-dirs.dirs', () async {
    system();
    userDirs(
      '# written by xdg-user-dirs-update\n'
      'XDG_DOCUMENTS_DIR="\$HOME/Papers"\n'
      'XDG_DOWNLOAD_DIR="/mnt/incoming"\n',
    );
    expect((await AppDirs.documents()).path, '${home.path}/Papers');
    expect((await AppDirs.downloads())!.path, '/mnt/incoming');
  }, skip: !Platform.isLinux);

  test('no program and no file: HOME', () async {
    system();
    expect((await AppDirs.documents()).path, home.path);
    expect((await AppDirs.downloads())!.path, home.path);
  }, skip: !Platform.isLinux);

  test('a file without the line: HOME', () async {
    system();
    userDirs('XDG_MUSIC_DIR="\$HOME/Music"\n');
    expect((await AppDirs.documents()).path, home.path);
  }, skip: !Platform.isLinux);

  test('the program is there: its answer, whatever the file says', () async {
    system(documents: '/from/program', downloads: '/from/program/down');
    userDirs('XDG_DOCUMENTS_DIR="\$HOME/Papers"\n');
    expect((await AppDirs.documents()).path, '/from/program');
    expect((await AppDirs.downloads())!.path, '/from/program/down');
  });

  test(
    'off Linux a missing documents directory stays an error',
    () async {
      system();
      await expectLater(
        AppDirs.documents(),
        throwsA(isA<MissingPlatformDirectoryException>()),
      );
    },
    skip: Platform.isLinux,
  );

  test('a temporary directory the system only names is made', () async {
    final caches = '${home.path}/Library/Caches/im.example.app';
    PathProviderPlatform.instance = _Paths(null, null, temporary: caches);
    expect(Directory(caches).existsSync(), isFalse);
    final given = await AppDirs.temporary();
    expect(given.path, caches);
    expect(given.existsSync(), isTrue);
  });
}
