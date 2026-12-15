// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:ui' show AppExitResponse;

import 'package:barechat/barechat/features/desktop_exit.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => DesktopExitController().resetForTest());
  tearDown(() => DesktopExitController().resetForTest());

  test('an exit request tears the backend down once and lets the app exit',
      () async {
    var calls = 0;
    DesktopExitController.teardownOverrideForTest = () async => calls++;
    final controller = DesktopExitController();

    expect(await controller.handleExitRequest(), AppExitResponse.exit);
    // A second request (window close and Ctrl+Q both arrive) must not
    // destroy an already destroyed client.
    expect(await controller.handleExitRequest(), AppExitResponse.exit);
    expect(calls, 1);
  });

  test('a failing teardown still lets the app exit', () async {
    DesktopExitController.teardownOverrideForTest =
        () async => throw StateError('boom');

    expect(
      await DesktopExitController().handleExitRequest(),
      AppExitResponse.exit,
    );
  });
}
