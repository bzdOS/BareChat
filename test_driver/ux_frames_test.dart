// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Driver for `flutter drive` on Windows.
//
// The frames themselves are captured inside the test, not by the driver: with
// `flutter drive -d windows` the test runs in the app's own process, so it can
// write PNGs wherever it likes and the driver only has to report the outcome and
// a non-zero exit if the test failed -- which is what CI needs to gate on.
//
// This driver exists because `flutter drive` requires a `test_driver` entry
// point; `flutter test` does not, but `flutter test` on Windows builds through
// the `INSTALL` CMake project, which copies the binary into
// C:\Program Files\barechat and fails there for an unprivileged account
// (MSB3073). `flutter drive` builds and launches without that step, so it is
// the route that works on this guest.

import 'dart:io';

import 'package:integration_test/integration_test_driver_extended.dart';

Future<void> main() async {
  await integrationDriver(
    onScreenshot: (String name, List<int> bytes, [Map<String, Object?>? args]) async {
      // The test writes the frames itself; this is the fallback path for any
      // screenshot the binding hands the driver instead.
      const String _framesOutEnv = String.fromEnvironment('FRAMES_OUT');
      final dir = _framesOutEnv.isNotEmpty
          ? Directory(_framesOutEnv)
          : Directory.systemTemp;
      dir.createSync(recursive: true);
      File('${dir.path}${Platform.pathSeparator}$name.png')
          .writeAsBytesSync(bytes);
      stderr.writeln('driver captured $name ${bytes.length} bytes');
      return true;
    },
  );
}
