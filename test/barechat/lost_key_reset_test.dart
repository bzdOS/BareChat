// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// "I lost my recovery key": runLostKeyReset asks first (old encrypted history
// held only by the old backup is given up), only then resets the backup and
// shows the NEW key once. A cancelled dialog changes nothing; a failed reset
// shows the failure and no key.
import 'package:barechat/barechat/domain/history_backup_capable.dart';
import 'package:barechat/barechat/ui/history_backup_prompt.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

const _newKey = 'EsTc NEW1 KEY2 abcd';

class _Backend implements HistoryBackupCapable {
  _Backend(this.reply);
  final Map<String, dynamic> Function() reply;
  int resets = 0;

  @override
  Future<Map<String, dynamic>> ensureHistoryBackup() =>
      throw UnimplementedError();

  @override
  Future<Map<String, dynamic>> resetHistoryBackup() async {
    resets++;
    return reply();
  }
}

Future<bool?> _open(WidgetTester tester, _Backend backend) async {
  bool? result;
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await runLostKeyReset(context, backend),
            child: const Text('go'),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('go'));
  await tester.pumpAndSettle();
  return result;
}

void main() {
  setUp(
    () => FlutterSecureStoragePlatform.instance = TestFlutterSecureStoragePlatform(
      <String, String>{},
    ),
  );
  testWidgets('cancelling the confirmation resets nothing', (tester) async {
    final b = _Backend(() => {'state': 'created', 'recovery_key': _newKey});
    await _open(tester, b);
    expect(find.text('Reset the key backup?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(b.resets, 0);
    expect(find.text(_newKey), findsNothing);
  });

  testWidgets('confirming resets once and shows the new key', (tester) async {
    final b = _Backend(() => {'state': 'created', 'recovery_key': _newKey});
    await _open(tester, b);
    await tester.tap(find.text('Reset'));
    await tester.pumpAndSettle();
    expect(b.resets, 1);
    expect(find.text('Your recovery key'), findsOneWidget);
    // The key sits behind the reveal toggle: reveal it.
    await tester.tap(find.text('Reveal'));
    await tester.pumpAndSettle();
    expect(find.text(_newKey), findsOneWidget);
  });

  testWidgets('a failed reset shows the failure and no key', (tester) async {
    final b = _Backend(() => {'state': 'error', 'error_kind': 'delete_old_backup'});
    await _open(tester, b);
    await tester.tap(find.text('Reset'));
    await tester.pumpAndSettle();
    expect(b.resets, 1);
    expect(find.text('Your recovery key'), findsNothing);
    expect(find.textContaining('Could not reset the key backup'), findsOneWidget);
  });
}
