// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Nothing the app prints in a desktop release build reaches stdout, and a
/// directory is asked of the system once.
library;

import 'dart:async';
import 'dart:io';

import 'package:barechat/barechat/app/app_dirs.dart';
import 'package:barechat/barechat/app/app_output.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _CountingPaths extends PathProviderPlatform {
  final Map<String, int> asked = <String, int>{};
  bool fail = false;

  Future<String?> _answer(String name) async {
    asked[name] = (asked[name] ?? 0) + 1;
    if (fail) throw StateError('no answer');
    return '/dirs/$name';
  }

  @override
  Future<String?> getApplicationDocumentsPath() => _answer('documents');

  @override
  Future<String?> getDownloadsPath() => _answer('downloads');
}

List<String> _printedOutside({required bool quiet, required String mark}) {
  final printed = <String>[];
  final before = debugPrint;
  runZoned(
    () => runWithAppOutput(() {
      // ignore: avoid_print
      print('$mark print');
      debugPrint('$mark debugPrint');
      debugPrintSynchronously('$mark synchronous');
    }, quiet: quiet),
    zoneSpecification: ZoneSpecification(
      print: (self, parent, zone, line) => printed.add(line),
    ),
  );
  debugPrint = before;
  return printed;
}

void main() {
  test('a quiet run prints nothing and keeps every line', () {
    expect(_printedOutside(quiet: true, mark: 'kept'), isEmpty);
    expect(
      keptOutput,
      containsAll(<String>[
        'kept print',
        'kept debugPrint',
        'kept synchronous',
      ]),
    );
  });

  test('a run that was asked to print does', () {
    expect(_printedOutside(quiet: false, mark: 'out'), contains('out print'));
  });

  test('quiet is the desktop release build nobody asked to print', () {
    bool quiet(
      TargetPlatform platform, {
      bool release = true,
      Map<String, String> environment = const <String, String>{},
    }) => keepsOffStdout(
      release: release,
      platform: platform,
      environment: environment,
    );
    expect(quiet(TargetPlatform.linux), isTrue);
    expect(quiet(TargetPlatform.windows), isTrue);
    expect(quiet(TargetPlatform.macOS), isTrue);
    expect(quiet(TargetPlatform.android), isFalse);
    expect(quiet(TargetPlatform.linux, release: false), isFalse);
    expect(
      quiet(TargetPlatform.linux, environment: {kStdoutLogEnv: '1'}),
      isFalse,
    );
    expect(
      quiet(TargetPlatform.linux, environment: {kStdoutLogEnv: '0'}),
      isTrue,
    );
    expect(
      quiet(TargetPlatform.linux, environment: {'BARECHAT_INPUT_TRACE': '1'}),
      isFalse,
    );
  });

  test('the app starts inside the redirect', () {
    expect(
      File('lib/main.dart').readAsStringSync(),
      contains('runWithAppOutput('),
    );
  });

  test('a directory is asked for once, and again after a failure', () async {
    final before = PathProviderPlatform.instance;
    addTearDown(() => PathProviderPlatform.instance = before);
    final paths = _CountingPaths();
    PathProviderPlatform.instance = paths;
    AppDirs.forget();

    paths.fail = true;
    await expectLater(AppDirs.documents(), throwsStateError);
    paths.fail = false;
    for (var i = 0; i < 3; i++) {
      expect((await AppDirs.documents()).path, '/dirs/documents');
      expect((await AppDirs.downloads())!.path, '/dirs/downloads');
    }
    expect(paths.asked, {'documents': 2, 'downloads': 1});
  });

  test('lib asks path_provider in one place only', () {
    final call = RegExp(
      r'get(ApplicationDocuments|ApplicationSupport|Temporary|Downloads)Directory\b',
    );
    final elsewhere = <String>[
      for (final f in Directory('lib').listSync(recursive: true))
        if (f is File &&
            f.path.endsWith('.dart') &&
            !f.path.endsWith('app/app_dirs.dart') &&
            f.readAsLinesSync().any(
              (l) => !l.trimLeft().startsWith('//') && call.hasMatch(l),
            ))
          f.path,
    ];
    expect(elsewhere, isEmpty);
  });
}
