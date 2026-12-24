// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Run by no_sync_io_on_ui_test.dart: prints the given number of 100-byte-or-
// less lines off the thread, then says on stderr that printing has returned.
import 'dart:io';

import 'package:barechat/barechat/app/stdout_off_thread.dart';

Future<void> main(List<String> args) async {
  final count = int.parse(args.single);
  final pad = count > kWaitingLines ? ' ${'x' * 100}' : '';
  for (var i = 0; i < count; i++) {
    writeOffThread('line $i$pad');
  }
  stderr.writeln('printed');
}
