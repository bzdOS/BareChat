// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A merged semantics node keeps one tap action: a container given an id with
// withSemanticsId loses every other control it holds. In debug builds the
// merge itself reports that, so any widget test that paints such a place goes
// red; these tests pin the check.
import 'dart:io';

import 'package:barechat/barechat/ui/utils.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

Future<Object?> _pump(WidgetTester tester, Widget child) async {
  await tester.pumpWidget(
    MaterialApp(home: Scaffold(body: Center(child: child))),
  );
  return tester.takeException();
}

Widget _row() => Row(
  mainAxisSize: MainAxisSize.min,
  children: [
    TextButton(onPressed: () {}, child: const Text('open')),
    TextButton(onPressed: () {}, child: const Text('remove')),
  ],
);

void main() {
  testWidgets('an id on a container with two buttons is an error', (
    tester,
  ) async {
    final error = await _pump(tester, withSemanticsId('card', _row()));
    expect('$error', contains('"card" merges 2 controls'));
  });

  testWidgets('a tappable row with a button of its own is an error', (
    tester,
  ) async {
    final error = await _pump(
      tester,
      withSemanticsId(
        'row',
        InkWell(
          onTap: () {},
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(onPressed: () {}, icon: const BCIcon(BCIcons.plus)),
              const SizedBox(width: 100, child: Text('name')),
            ],
          ),
        ),
      ),
    );
    expect('$error', contains('"row" merges 2 controls'));
  });

  testWidgets('the container variant keeps both buttons', (tester) async {
    final handle = tester.ensureSemantics();
    expect(
      await _pump(tester, withContainerSemanticsId('card', _row())),
      isNull,
    );
    expect(find.semantics.byLabel('open'), findsOne);
    expect(find.semantics.byLabel('remove'), findsOne);
    handle.dispose();
  });

  testWidgets('one control, wrapped or with text, is fine', (tester) async {
    for (final control in [
      FilledButton(onPressed: () {}, child: const Text('one')),
      Semantics(
        button: true,
        onTap: () {},
        child: GestureDetector(onTap: () {}, child: const Text('wrapped')),
      ),
      SizedBox(
        width: 300,
        child: SwitchListTile(
          value: true,
          onChanged: (_) {},
          title: const Text('switch'),
        ),
      ),
    ]) {
      expect(await _pump(tester, withSemanticsId('one', control)), isNull);
    }
  });

  test('lib/ creates MergeSemantics only through the checked helper', () {
    final bare = <String>[
      for (final file in Directory('lib').listSync(recursive: true))
        if (file is File &&
            file.path.endsWith('.dart') &&
            !file.path.endsWith('barechat/ui/utils.dart'))
          for (final (index, line) in file.readAsLinesSync().indexed)
            if (line.contains(RegExp(r'\bMergeSemantics\(')) &&
                !line.trimLeft().startsWith('//'))
              '${file.path}:${index + 1}',
    ];
    expect(bare, isEmpty, reason: 'use mergedControlSemantics');
  });
}
