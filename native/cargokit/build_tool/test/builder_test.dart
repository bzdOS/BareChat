// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:io';
import 'package:build_tool/src/builder.dart';
import 'package:test/test.dart';

void main() {
  test('parseBuildConfiguration', () {
    var b = BuildEnvironment.parseBuildConfiguration('debug');
    expect(b, BuildConfiguration.debug);

    b = BuildEnvironment.parseBuildConfiguration('profile');
    expect(b, BuildConfiguration.profile);

    b = BuildEnvironment.parseBuildConfiguration('release');
    expect(b, BuildConfiguration.release);

    b = BuildEnvironment.parseBuildConfiguration('debug-dev');
    expect(b, BuildConfiguration.debug);

    b = BuildEnvironment.parseBuildConfiguration('profile');
    expect(b, BuildConfiguration.profile);

    b = BuildEnvironment.parseBuildConfiguration('profile-prod');
    expect(b, BuildConfiguration.profile);

    // fallback to release
    b = BuildEnvironment.parseBuildConfiguration('unknown');
    expect(b, BuildConfiguration.release);
  });

  test('cargoTargetSelectionArgs adds --lib', () {
    expect(cargoTargetSelectionArgs([]), ['--lib']);
    expect(cargoTargetSelectionArgs(['--features', 'x']),
        ['--lib', '--features', 'x']);
  });

  test('cargoTargetSelectionArgs respects explicit target selection', () {
    expect(cargoTargetSelectionArgs(['--bins']), ['--bins']);
    expect(cargoTargetSelectionArgs(['--bin=foo']), ['--bin=foo']);
    expect(cargoTargetSelectionArgs(['--lib']), ['--lib']);
  });

  test('RustBuilder.build passes its extra args through cargoTargetSelectionArgs',
      () {
    // The cargo invocation is assembled inline and needs a toolchain to run,
    // so guard the call site at source level: dropping the helper from it
    // would silently bring the needless bin builds back.
    final src = File('lib/src/builder.dart').readAsStringSync();
    expect(src, contains('...cargoTargetSelectionArgs(extraArgs),'));
    expect(src, isNot(contains('        ...extraArgs,\n')));
  });
}
