// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// purpose: A script activates an element of the running app by the schema's
//   semantics id and position, not by its caption.
// END_AI_HEADER

import 'package:barechat/barechat/features/dev_inspect_server.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('the n-th element of an id resolves to the node that taps', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final tapped = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: Column(
            children: [
              for (var i = 0; i < 2; i++)
                Semantics(
                  identifier: AccountSwitchIds.accountSwitchRows,
                  child: ListTile(
                    title: Text('row $i'),
                    onTap: () => tapped.add(i),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    final owner = tester.binding.renderViews.first.owner!.semanticsOwner!;
    final root = owner.rootSemanticsNode!;

    final match = DevInspectServer.matchByIdentifier(
      root,
      AccountSwitchIds.accountSwitchRows,
      1,
    );
    owner.performAction(match.single.id, SemanticsAction.tap);
    await tester.pump();

    expect(tapped, [1]);
    expect(
      DevInspectServer.matchByIdentifier(
        root,
        AccountSwitchIds.accountSwitchRows,
        2,
      ),
      isEmpty,
    );
    handle.dispose();
  });
}
