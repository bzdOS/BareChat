// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// What a desktop release build prints reaches stdout without the printing
/// thread waiting for it, and a directory is asked of the system once.
library;

import 'dart:async';
import 'dart:convert';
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

/// A process of its own that prints through the writer; see the script.
Future<Process> _printer(String lines) {
  final dart =
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/dart-sdk/bin/'
      'dart${Platform.isWindows ? '.exe' : ''}';
  return Process.start(dart, <String>[
    '--packages=.dart_tool/package_config.json',
    'test/barechat/support/print_lines.dart',
    lines,
  ]);
}

void main() {
  test('off the thread, print and debugPrint go to the writer in order', () {
    final written = <String>[];
    final direct = <String>[];
    final before = debugPrint;
    runZoned(
      () => runWithAppOutput(
        () {
          // ignore: avoid_print
          print('a print');
          debugPrint('a debugPrint');
          debugPrintSynchronously('a synchronous');
        },
        offThread: true,
        write: written.add,
      ),
      zoneSpecification: ZoneSpecification(
        print: (self, parent, zone, line) => direct.add(line),
      ),
    );
    debugPrint = before;
    const lines = <String>['a print', 'a debugPrint', 'a synchronous'];
    expect(written, lines);
    expect(keptOutput, containsAllInOrder(lines));
    expect(direct, isEmpty);
  });

  test('only a desktop release build prints off the thread', () {
    bool off(TargetPlatform platform, {bool release = true}) =>
        printsOffThread(release: release, platform: platform);
    expect(off(TargetPlatform.linux), isTrue);
    expect(off(TargetPlatform.windows), isTrue);
    expect(off(TargetPlatform.macOS), isTrue);
    expect(off(TargetPlatform.android), isFalse);
    expect(off(TargetPlatform.linux, release: false), isFalse);
  });

  test('the lines reach stdout of a real process, in order', () async {
    final child = await _printer('3');
    final out = await child.stdout.transform(utf8.decoder).join();
    expect(await child.exitCode, 0);
    expect(const LineSplitter().convert(out), <String>[
      'line 0',
      'line 1',
      'line 2',
    ]);
  });

  test('printing returns while nobody reads the pipe', () async {
    // A megabyte into a pipe that holds a few tens of kilobytes: stdout is
    // not listened to.
    final child = await _printer('10000');
    addTearDown(child.kill);
    final said = await child.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first
        .timeout(const Duration(seconds: 60));
    expect(said, 'printed');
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
