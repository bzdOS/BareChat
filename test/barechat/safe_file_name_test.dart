// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:convert';

import 'package:barechat/barechat/features/safe_file_name.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('non-Latin names survive unchanged', () {
    expect(safeFileName('отчёт 2026.pdf'), 'отчёт 2026.pdf');
    expect(safeFileName('日本語.txt'), '日本語.txt');
  });

  test('only forbidden characters are replaced', () {
    expect(safeFileName('a/b\\c:d*e?.txt'), 'a_b_c_d_e_.txt');
    expect(safeFileName('q"<>|x\u0001\u007F.txt'), 'q____x__.txt');
  });

  test('trailing dots and spaces are stripped', () {
    expect(safeFileName('name...'), 'name');
    expect(safeFileName('  name. '), 'name');
  });

  test('empty, dots and spaces give the fallback', () {
    expect(safeFileName('', fallback: 'fb'), 'fb');
    expect(safeFileName('...', fallback: 'fb'), 'fb');
    expect(safeFileName('..', fallback: 'fb'), 'fb');
    expect(safeFileName('   ', fallback: 'fb'), 'fb');
  });

  test('Windows reserved names get a prefix', () {
    expect(safeFileName('CON.txt'), '_CON.txt');
    expect(safeFileName('nul'), '_nul');
    expect(safeFileName('Lpt3.tar.gz'), '_Lpt3.tar.gz');
    expect(safeFileName('console.txt'), 'console.txt');
  });

  test('a long Cyrillic name is capped at 255 UTF-8 bytes, keeps .pdf', () {
    final name = '${'ж' * 150}.pdf';
    expect(utf8.encode(name).length, greaterThan(255));
    final out = safeFileName(name);
    final bytes = utf8.encode(out);
    expect(bytes.length, lessThanOrEqualTo(255));
    expect(out.endsWith('.pdf'), isTrue);
    expect(out, startsWith('ж'));
    expect(utf8.decode(bytes), out); // valid UTF-8, no split code point
    // astral code points are never cut either
    final emoji = safeFileName('${'😀' * 100}.png');
    expect(utf8.encode(emoji).length, lessThanOrEqualTo(255));
    expect(emoji.endsWith('.png'), isTrue);
  });
}
