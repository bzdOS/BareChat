// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

import 'package:barechat/barechat/diag_trace.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  late File file;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('diag_trace_test');
    file = File('${dir.path}/startup-trace.txt');
    diagTraceEnabled = true;
    diagTraceDir = null;
  });
  tearDown(() {
    diagTraceEnabled = true;
    diagTraceDir = null;
    dir.deleteSync(recursive: true);
  });

  test('lines traced before the directory is known are written, in order, after it', () {
    diagTrace('one');
    diagTrace('two');
    expect(file.existsSync(), isFalse);
    diagTraceDir = dir.path;
    diagTrace('three');
    final lines = file.readAsLinesSync();
    expect(lines, hasLength(3));
    expect(lines[0], endsWith(' one'));
    expect(lines[1], endsWith(' two'));
    expect(lines[2], endsWith(' three'));
  });

  test('switched off, nothing is recorded or written', () {
    diagTraceEnabled = false;
    diagTraceDir = dir.path;
    diagTrace('never');
    expect(file.existsSync(), isFalse);
    // And nothing was held back to appear once it is switched on.
    diagTraceEnabled = true;
    diagTrace('after');
    expect(file.readAsLinesSync(), hasLength(1));
  });

  test('an unwritable directory does not throw', () {
    diagTraceDir = '${dir.path}/missing/deeper';
    expect(() => diagTrace('x'), returnsNormally);
  });
}
