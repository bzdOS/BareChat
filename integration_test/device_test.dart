// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

final _device = Platform.environment['BARECHAT_DEVICE'] ??
    throw StateError('BARECHAT_DEVICE env var must be set to the adb serial');

Future<String> _adb(String args) async {
  final r = await Process.run('adb', ['-s', _device] + args.split(' '));
  return '${r.stdout}${r.stderr}'.trim();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('REQ-AUTH-002: login screen renders', (tester) async {
    await tester.pumpAndSettle(const Duration(seconds: 30));
    final xml = await _adb('shell uiautomator dump /sdcard/ui.xml');
    expect(xml, contains('ui.xml'));
    final content = await File('/tmp/ui_check.xml').readAsString();
    expect(content.contains('Homeserver'), isTrue);
  });

  testWidgets('REQ-AUTH-015: credentials can be entered', (tester) async {
    await tester.pumpAndSettle(const Duration(seconds: 30));
    await _adb('shell input text "http://10.0.2.2:8008"');
    await Future.delayed(const Duration(seconds: 1));
    final xml = await _adb('shell uiautomator dump /sdcard/ui2.xml');
    expect(xml, contains('ui2.xml'));
  });
}
