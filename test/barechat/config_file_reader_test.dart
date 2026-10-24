// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

import 'package:barechat/config/config_file_reader_io.dart';
import 'package:flutter_test/flutter_test.dart';

/// REQ-AUTH-019: config.json now has effect on native platforms (Android/
/// iOS/Linux/macOS/Windows), not just web — see config_file_reader_io.dart's
/// doc comment for the gap this closes. `Directory.current` is overridden
/// via `IOOverrides` (a real dart:io testing hook, not a fake/mock of our
/// own) so this exercises the actual file-reading code path without ever
/// touching this repo's own working directory.
void main() {
  // covers: REQ-AUTH-019
  test(
    'readLocalConfigJson reads config.json from the current working directory',
    () async {
      final tmp = await Directory.systemTemp.createTemp(
        'barechat_config_test_',
      );
      try {
        await File('${tmp.path}/config.json').writeAsString(
          '{"homeserverListUrl":"https://example.org/servers.json"}',
        );
        final result = await IOOverrides.runZoned(
          readLocalConfigJson,
          getCurrentDirectory: () => tmp,
        );
        expect(result, isNotNull);
        expect(result, contains('homeserverListUrl'));
      } finally {
        await tmp.delete(recursive: true);
      }
    },
  );

  test(
    'readLocalConfigJson returns null (does not throw) when no config.json is found',
    () async {
      final tmp = await Directory.systemTemp.createTemp(
        'barechat_config_test_empty_',
      );
      try {
        final result = await IOOverrides.runZoned(
          readLocalConfigJson,
          getCurrentDirectory: () => tmp,
        );
        // Only asserts the cwd candidate found nothing (no config.json was
        // written into tmp) — readLocalConfigJson also checks the running
        // executable's own directory as a second candidate, which this test
        // doesn't control; that directory not containing a config.json is a
        // safe assumption for a Dart/Flutter SDK install, not something this
        // test fakes.
        expect(result, isNull);
      } finally {
        await tmp.delete(recursive: true);
      }
    },
  );
}
