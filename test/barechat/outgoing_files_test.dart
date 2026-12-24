// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/app/outgoing_files.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(OutgoingFiles.clear);

  test('waiting for the files ends when the last one is gone', () async {
    for (final name in ['a', 'b']) {
      OutgoingFiles.expect(
        OutgoingFile('!r', name, 'text/plain', () async => [1]),
      );
    }
    var drained = false;
    final wait = OutgoingFiles.drained().then((_) => drained = true);
    OutgoingFiles.hand('!r', 'a');
    await pumpEventQueue();
    expect(drained, isFalse);
    OutgoingFiles.hand('!r', 'b');
    await wait;
    expect(drained, isTrue);
  });
}
