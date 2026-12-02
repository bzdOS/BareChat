// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Measurement for the 30 s seen when adding an account while the current
// account's server is unreachable: each step of that path is traced with its
// elapsed milliseconds. This checks the helper writes start before done, in
// order, with a number, and that every step is still wired to it.
import 'dart:io';

import 'package:barechat/barechat/diag_trace.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  late File file;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('diag_traced_test');
    file = File('${dir.path}/startup-trace.txt');
    diagTraceEnabled = true;
    diagTraceDir = dir.path;
  });
  tearDown(() {
    diagTraceDir = null;
    dir.deleteSync(recursive: true);
  });

  test('a fake slow step is traced start then done with ms, in order', () async {
    final order = <String>[];
    await diagTraced('TL bgInit', () async {
      order.add('body');
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await diagTraced('TL login', () async {});
    final lines = file.readAsLinesSync();
    expect(lines, hasLength(4));
    expect(lines[0], endsWith(' TL bgInit start'));
    expect(lines[1], matches(RegExp(r' TL bgInit done ms=\d+$')));
    expect(int.parse(RegExp(r'ms=(\d+)').firstMatch(lines[1])!.group(1)!),
        greaterThanOrEqualTo(25));
    expect(lines[2], endsWith(' TL login start'));
    expect(lines[3], matches(RegExp(r' TL login done ms=\d+$')));
    expect(order, ['body']);
  });

  test('a failing step is traced as failed and rethrown', () async {
    await expectLater(
        diagTraced('TL login', () async => throw StateError('x')),
        throwsStateError);
    final lines = file.readAsLinesSync();
    expect(lines[1], matches(RegExp(r' TL login failed ms=\d+$')));
  });

  test('every measured step is wired to diagTraced', () {
    final bg = File('lib/barechat/app/background_account_session.dart').readAsStringSync();
    final tl = File('lib/barechat/features/dev_test_login.dart').readAsStringSync();
    expect(bg, contains("diagTraced('TL bgInit'"));
    for (final l in ['TL beginAdd', 'TL login', 'TL addAccount', 'TL startSync']) {
      expect(tl, contains("diagTraced('$l'"), reason: l);
    }
  });
}
