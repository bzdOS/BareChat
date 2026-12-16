// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_WIDGET_VOCAB_TEST
/// purpose: The committed vocabulary is exactly what WIDGETS.md generates, and
///   it names every widget the client library registers. One source, no drift.
/// input: lib/widgets/hub/WIDGETS.md and the two generated files.
/// accepted: green; regenerating changes nothing (deterministic).
// END_WIDGET_VOCAB_TEST
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:barechat/widgets/hub/hub_widget_library.dart';
import 'package:barechat/widgets/hub/widget_vocab.dart';

import 'gen_widget_vocab.dart' as gen;

void main() {
  test('generated vocabulary is up to date with WIDGETS.md', () {
    final names = gen.parseWidgetNames(
      File('lib/widgets/hub/WIDGETS.md').readAsLinesSync(),
    );
    expect(names, isNotEmpty);
    expect(
      File('lib/widgets/hub/widget_vocab.txt').readAsStringSync(),
      gen.renderTxt(names),
    );
    expect(
      File('lib/widgets/hub/widget_vocab.dart').readAsStringSync(),
      gen.renderDart(names),
    );
    expect(kHubWidgetNames, names);
  });

  test('every registered widget name is in the vocabulary', () {
    final registered = createHubWidgetLibrary().widgets.keys.toSet();
    expect(kHubWidgetNames.toSet(), containsAll(registered));
  });
}
