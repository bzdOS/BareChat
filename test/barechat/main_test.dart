// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// REQ-PLAT-013: `--version` prints the version and exits; any other
/// argument prints a usage message instead of silently launching the GUI
/// unchanged. `main()` itself calls `dart:io`'s `exit()`, which can't be
/// safely invoked from a test (it would kill the test process) — this
/// exercises `cliArgsResult`, the pure decision logic `main` calls before
/// doing so.
import 'package:barechat/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'chat.barechat.barechat',
      version: '1.0.1',
      buildNumber: '1',
      buildSignature: '',
    );
  });

  // covers: REQ-PLAT-013
  test(
    'no arguments: returns null (continue into the normal GUI launch)',
    () async {
      expect(await cliArgsResult(const []), isNull);
    },
  );

  // covers: REQ-PLAT-013
  test(
    '--version: exit code 0, prints the real (non-hardcoded) app version',
    () async {
      final result = await cliArgsResult(const ['--version']);
      expect(result, isNotNull);
      expect(result!.$1, 0);
      expect(result.$2, 'BareChat v1.0.1');
    },
  );

  // covers: REQ-PLAT-013
  test('an unrecognized flag: exit code 64 (EX_USAGE), prints usage, does not '
      'fall through to the normal GUI launch', () async {
    final result = await cliArgsResult(const ['--bogus']);
    expect(result, isNotNull);
    expect(result!.$1, 64);
    expect(result.$2, kCliUsage);
  });

  // covers: REQ-PLAT-013
  test('a positional (non-flag) argument is treated the same as an '
      'unrecognized flag', () async {
    final result = await cliArgsResult(const ['some/file/path']);
    expect(result, isNotNull);
    expect(result!.$1, 64);
  });

  test('REQ-PUSH-015: --unifiedpush-bg (the flag unifiedpush_android\'s own '
      'headless FlutterEngine passes to main() on a background push wake) '
      'is treated as normal startup, not a CLI usage error', () async {
    // Before this fix, this returned (64, kCliUsage) like any other
    // unrecognized flag, and main() called exit(64) with it — killing the
    // whole headless engine process before UnifiedPush.initialize() ever
    // ran, on every single background wake.
    expect(await cliArgsResult(const [kUnifiedPushBackgroundArg]), isNull);
  });
}
