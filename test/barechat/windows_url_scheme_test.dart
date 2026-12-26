// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// What the app writes to the Windows registry for im.barechat: and matrix:.
import 'package:barechat/barechat/features/windows_url_scheme.dart';
import 'package:flutter_test/flutter_test.dart';

const _exe = r'C:\Program Files\BareChat\barechat.exe';
const _command = '"$_exe" "%1"';

List<RegistryValue> _writes({
  Map<String, String> own = const {},
  String? matrixHolder,
}) => urlSchemeWrites(
  exe: _exe,
  own: (key, name) => own['$key|$name'],
  effective: (scheme) => scheme == 'matrix' ? matrixHolder : null,
);

String? _commandFor(List<RegistryValue> writes, String scheme) {
  for (final v in writes) {
    if (v.key == 'Software\\Classes\\$scheme\\shell\\open\\command') {
      return v.value;
    }
  }
  return null;
}

void main() {
  test('a clean system gets both schemes, the path quoted', () {
    final writes = _writes();
    expect(_commandFor(writes, 'im.barechat'), _command);
    expect(_commandFor(writes, 'matrix'), _command);
    expect(
      writes.where((v) => v.name == 'URL Protocol').map((v) => v.key),
      [r'Software\Classes\im.barechat', r'Software\Classes\matrix'],
    );
  });

  test('nothing is written when everything already says this program', () {
    final own = {for (final v in _writes()) '${v.key}|${v.name}': v.value};
    expect(_writes(own: own, matrixHolder: _command), isEmpty);
  });

  test('im.barechat follows the program that runs now', () {
    final own = {
      r'Software\Classes\im.barechat\shell\open\command|':
          r'"D:\old\barechat.exe" "%1"',
    };
    expect(_commandFor(_writes(own: own), 'im.barechat'), _command);
  });

  test('another program keeps matrix', () {
    for (final holder in [
      r'"C:\Apps\Element\Element.exe" "%1"',
      r'C:\tools\nheko.exe %1',
    ]) {
      final writes = _writes(matrixHolder: holder);
      expect(_commandFor(writes, 'matrix'), isNull, reason: holder);
      expect(_commandFor(writes, 'im.barechat'), _command);
    }
  });

  test('matrix held by another copy of this app is taken over', () {
    final writes = _writes(matrixHolder: r'"D:\old\BareChat.exe" "%1"');
    expect(_commandFor(writes, 'matrix'), _command);
  });
}
