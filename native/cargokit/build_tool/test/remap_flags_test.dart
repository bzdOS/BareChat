// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:io';

import 'package:build_tool/src/remap_flags.dart';
import 'package:test/test.dart';

void main() {
  const us = '\x1f';

  test('appendRemapFlags appends three pairs to existing flags, keeps them', () {
    final out = appendRemapFlags(
      existing: '-L$us/x',
      cargoHome: ['/h/.cargo'],
      sysroot: ['/h/.rustup/tc'],
      repoRoot: ['/w/repo'],
    );
    expect(out.split(us), [
      '-L',
      '/x',
      '--remap-path-prefix=/h/.cargo=/cargo',
      '--remap-path-prefix=/h/.rustup/tc=/rustc',
      '--remap-path-prefix=/w/repo=/barechat',
    ]);
  });

  test('appendRemapFlags is idempotent and deterministic', () {
    String run(String e) => appendRemapFlags(
        existing: e, cargoHome: ['/a', '/a'], sysroot: ['/b'], repoRoot: ['/c']);
    final once = run('');
    expect(run(once), once);
    expect(run(''), once);
  });

  test('existingRustFlags prefers the encoded variable, folds RUSTFLAGS', () {
    expect(existingRustFlags({'CARGO_ENCODED_RUSTFLAGS': 'a${us}b', 'RUSTFLAGS': 'z'}),
        'a${us}b');
    expect(existingRustFlags({'RUSTFLAGS': '-C  debuginfo=1'}), '-C${us}debuginfo=1');
    expect(existingRustFlags({}), '');
  });

  test('remapFlagsFor honours CARGO_HOME, else HOME/.cargo', () {
    final tmp = Directory.systemTemp.createTempSync('remap');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final a = remapFlagsFor(
        base: {'CARGO_HOME': '/nowhere/ch'}, sysroot: '/nowhere/sr', repoRoot: '/nowhere/r')
      .split(us);
    expect(a, contains('--remap-path-prefix=/nowhere/ch=/cargo'));
    expect(a, contains('--remap-path-prefix=/nowhere/sr=/rustc'));
    expect(a, contains('--remap-path-prefix=/nowhere/r=/barechat'));
    final b = remapFlagsFor(
        base: {'HOME': '/nowhere/home'}, sysroot: '/nowhere/sr', repoRoot: '/nowhere/r');
    expect(b, contains('--remap-path-prefix=/nowhere/home/.cargo=/cargo'));
  });

  test('RustBuilder.build routes release builds through remapFlagsFor', () {
    final src = File('lib/src/builder.dart').readAsStringSync();
    expect(src, contains('remapFlagsFor('));
    expect(src, contains("buildEnv['CARGO_ENCODED_RUSTFLAGS']"));
    expect(src, contains('environment: buildEnv,'));
  });
}
