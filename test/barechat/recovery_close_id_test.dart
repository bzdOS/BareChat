// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The recovery-key dialog's Close action carries the schema Semantics
// identifier `dialog.recovery-close` (the Android scenario closes the dialog
// by id, never by the localised label; it is now reached only through the
// user-initiated lost-key reset), while the shared revealable-secret
// dialog keeps `dialog.close` for its other user, the access-token dialog.
// After sign-in a freshly created backup shows no dialog at all: a snack bar
// notice (30 s) whose action opens the backup page; the key is never in it.
import 'package:barechat/barechat/domain/history_backup_capable.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show DialogIds;
import 'package:barechat/barechat/ui/history_backup_prompt.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/semantics.dart';

const _key = 'EsTc 1234 abcd 5678 EFGH';

class _Backup implements HistoryBackupCapable {
  @override
  Future<Map<String, dynamic>> ensureHistoryBackup() async => {
    'state': 'created',
    'recovery_key': _key,
  };

  @override
  Future<Map<String, dynamic>> resetHistoryBackup() async => {
    'state': 'created',
    'recovery_key': _key,
  };
}

void main() {
  setUp(() {
    FlutterSecureStoragePlatform.instance = TestFlutterSecureStoragePlatform(
      <String, String>{},
    );
  });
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

  testWidgets('the lost-key reset dialog Close is dialog.recovery-close', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpWithOpenButton(
      tester,
      (context) => runLostKeyReset(context, _Backup()),
    );
    await tester.tap(find.text('Reset'));
    await tester.pumpAndSettle();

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

  testWidgets(
    'after login a created backup shows a notice, no dialog, no key',
    (tester) async {
      final pushed = <String>[];
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (context, _) => Scaffold(
              body: Column(
                children: [
                  const Text('chat list'),
                  ElevatedButton(
                    onPressed: () =>
                        runHistoryBackupAfterLogin(context, _Backup()),
                    child: const Text('login'),
                  ),
                ],
              ),
            ),
          ),
          GoRoute(
            path: historyBackupRecoverRoute,
            builder: (context, state) {
              pushed.add(state.uri.path);
              return const Scaffold(body: Text('backup page'));
            },
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp.router(
          routerConfig: router,
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('login'));
      await tester.pumpAndSettle();

      // No dialog, no route pushed, the chat list is still in front.
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Your recovery key'), findsNothing);
      expect(pushed, isEmpty);
      expect(find.text('chat list'), findsOneWidget);
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.textContaining('Save your recovery key'), findsOneWidget);
      final bar = tester.widget<SnackBar>(find.byType(SnackBar));
      expect(bar.duration, const Duration(seconds: 30));
      expect(bar.persist, isFalse);
      // The key text is nowhere in the tree.
      expect(find.textContaining('EsTc'), findsNothing);
      expect(find.textContaining('abcd 5678'), findsNothing);
      expect(
        find.byWidgetPredicate(
          (w) => w is Text && (w.data ?? '').contains(_key),
        ),
        findsNothing,
      );

      await tester.tap(find.text('Show recovery key'));
      await tester.pumpAndSettle();
      expect(pushed, ['/bc/settings/backup']);
      expect(find.text('backup page'), findsOneWidget);
      expect(find.textContaining('EsTc'), findsNothing);
    },
  );
}
