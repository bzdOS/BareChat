// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A core that cannot list the pending sends says so: an empty list would take
// the unsent messages off the screen.
//
// Needs the built core, run like account_switch_wire_test.dart (BC_WIRE_HS).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:barechat/barechat/barechat_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final skip =
      Platform.environment['BC_WIRE_HS'] == null &&
      Platform.environment['BC_WIRE_REQUIRED'] != '1';
  test('an error from the core is an error, not an empty list', () async {
    final root = await Directory.systemTemp.createTemp('bcps');
    final backend = BareChatBackend();
    await backend.init(dbPath: '${root.path}/a.db');
    await expectLater(backend.getPendingSends('!no:localhost'), throwsA(anything));
  }, skip: skip ? 'BC_WIRE_HS not set' : false);
}
