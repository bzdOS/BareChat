// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/generated/import_pack.g.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'import pack machine follows happy path idle→picking→importing→done→idle',
    () {
      final sm = ImportPackMachine();
      expect(sm.state, ImportPackState.idle);
      expect(sm.dispatch(ImportPackEvent.start), isTrue);
      expect(sm.state, ImportPackState.picking);
      expect(sm.dispatch(ImportPackEvent.picked), isTrue);
      expect(sm.state, ImportPackState.importing);
      expect(sm.dispatch(ImportPackEvent.succeeded), isTrue);
      expect(sm.state, ImportPackState.done);
      expect(sm.dispatch(ImportPackEvent.reset), isTrue);
      expect(sm.state, ImportPackState.idle);
    },
  );

  test('unknown transitions are rejected', () {
    final sm = ImportPackMachine();
    expect(sm.dispatch(ImportPackEvent.succeeded), isFalse);
    expect(sm.state, ImportPackState.idle);
    expect(sm.dispatch(ImportPackEvent.failed), isFalse);
  });

  test('onTransition hook fires for each accepted event', () {
    final sm = ImportPackMachine();
    final seen = <String>[];
    sm.onTransition = (from, event, to) => seen.add('$from->$to');
    sm.dispatch(ImportPackEvent.start);
    expect(seen, ['ImportPackState.idle->ImportPackState.picking']);
  });

  test('guards reject via override', () {
    final sm = _StrictMachine();
    sm.dispatch(ImportPackEvent.start);
    expect(sm.dispatch(ImportPackEvent.picked), isFalse);
    expect(sm.rejectedEvent, ImportPackEvent.picked);
  });
}

class _StrictMachine extends ImportPackMachine {
  @override
  bool guard(ImportPackEvent event) => event != ImportPackEvent.picked;
}
