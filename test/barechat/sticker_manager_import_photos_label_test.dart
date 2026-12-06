// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The sticker manager's app-bar "make stickers from photos" button must carry
// its text as the semantics LABEL of the node that has the tap action:
// desktop accessibility bridges (AT-SPI on Linux) name a node from its label,
// and a tooltip-only IconButton reached the Linux reader with no name (the
// first live sticker run found no node with that text among 30). A label on a
// separate wrapper node without the action is no better: the scenario acts on
// the first matching node that has an action.
import 'package:barechat/barechat/ui/sticker_manager.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _pumpManager(WidgetTester tester, Locale locale) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: locale,
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: const Scaffold(body: BCStickerManager()),
    ),
  );
  // L10n's per-locale delegates load through timers: a bare frame is not enough.
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Every semantics node whose label starts with [prefix].
List<SemanticsNode> _nodesLabelled(WidgetTester tester, String prefix) {
  final out = <SemanticsNode>[];
  void walk(SemanticsNode n) {
    if (n.label.startsWith(prefix)) out.add(n);
    n.visitChildren((c) {
      walk(c);
      return true;
    });
  }

  walk(
    tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!,
  );
  return out;
}

void main() {
  // the per-locale l10n libraries are deferred: load both once on the real clock, or the second test's
  // MaterialApp never gets past its first frame inside the fake one
  setUpAll(() async {
    await L10n.delegate.load(const Locale('ru'));
    await L10n.delegate.load(const Locale('en'));
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  for (final c in const [
    (Locale('ru'), 'Сделать стикеры из ваших фото'),
    (Locale('en'), 'Make stickers from your photos'),
  ]) {
    testWidgets(
      '${c.$1}: the labelled import-photos node is the one with the tap action',
      (tester) async {
        final handle = tester.ensureSemantics();
        await _pumpManager(tester, c.$1);
        final tappable = _nodesLabelled(tester, c.$2)
            .where((n) => n.getSemanticsData().hasAction(SemanticsAction.tap))
            .toList();
        expect(
          tappable,
          hasLength(1),
          reason:
              'exactly one tappable node is named with the import-photos text',
        );
        expect(
          tappable.single.getSemanticsData().flagsCollection.isButton,
          isTrue,
        );
        handle.dispose();
      },
    );
  }
}
