// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The recovery-key dialog's Close action carries the schema Semantics
// identifier `dialog.recovery-close` (the Android scenario closes the dialog
// by id, never by the localised label), while the shared revealable-secret
// dialog keeps `dialog.close` for its other user, the access-token dialog.
import 'package:barechat/barechat/domain/history_backup_capable.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show DialogIds;
import 'package:barechat/barechat/ui/history_backup_prompt.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/semantics.dart';

const _key = 'EsTc 1234 abcd 5678 EFGH';

class _Backup implements HistoryBackupCapable {
  @override
  Future<Map<String, dynamic>> ensureHistoryBackup() async =>
      {'state': 'created', 'recovery_key': _key};

  @override
  Future<Map<String, dynamic>> resetHistoryBackup() =>
      throw UnimplementedError('not used here');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Every node carrying [id]; a merged-up child is part of its parent's node.
  List<SemanticsNode> nodesWithId(WidgetTester tester, String id) {
    final nodes = <SemanticsNode>[];
    void walk(SemanticsNode n) {
      if (!n.isMergedIntoParent && n.getSemanticsData().identifier == id) {
        nodes.add(n);
      }
      n.visitChildren((c) {
        walk(c);
        return true;
      });
    }

    walk(rootSemanticsNodeOf(tester));
    return nodes;
  }

  Future<void> pumpWithOpenButton(
    WidgetTester tester,
    Future<void> Function(BuildContext) open,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => open(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('the recovery-key dialog Close is dialog.recovery-close', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpWithOpenButton(
      tester,
      (context) => runHistoryBackupAfterLogin(context, _Backup()),
    );

    expect(find.text('Your recovery key'), findsOneWidget);
    final nodes = nodesWithId(tester, DialogIds.recoveryClose);
    expect(nodes, hasLength(1));
    // The id wrapper sits around the Close button, which is its only child.
    final close = <SemanticsNode>[];
    nodes.single.visitChildren((c) {
      if (c.getSemanticsData().flagsCollection.isButton) close.add(c);
      return true;
    });
    expect(close, hasLength(1));
    expect(close.single.getSemanticsData().label, 'Close');
    // Not the access-token dialog's id.
    expect(nodesWithId(tester, DialogIds.close), isEmpty);
    handle.dispose();
  });

  testWidgets('the shared dialog Close defaults to dialog.close', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpWithOpenButton(
      tester,
      (context) => showRevealableSecretDialog(
        context,
        title: 'Your access token',
        secret: _key,
        warning: 'Treat this like a password.',
      ),
    );

    expect(find.text('Your access token'), findsOneWidget);
    expect(nodesWithId(tester, DialogIds.close), hasLength(1));
    expect(nodesWithId(tester, DialogIds.recoveryClose), isEmpty);
    handle.dispose();
  });
}
