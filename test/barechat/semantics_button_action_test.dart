// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// `Semantics(button: true, excludeSemantics: true)` drops the child's tap
// action: the screen reader names the button and cannot press it.
import 'dart:io';
import 'dart:ui' show SemanticsAction;

import 'package:barechat/barechat/features/whats_new.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/room_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';

void main() {
  Future<void> pump(WidgetTester tester, Widget home) async {
    // the localizations are deferred libraries: load them outside the fake clock
    await tester.runAsync(() => L10n.delegate.load(const Locale('en')));
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: home,
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Press the node the way a screen reader does.
  Future<void> press(WidgetTester tester, String identifier) async {
    final node = tester.getSemantics(find.bySemanticsIdentifier(identifier));
    expect(
      node.getSemanticsData().hasAction(SemanticsAction.tap),
      isTrue,
      reason: '$identifier has no tap action',
    );
    node.owner!.performAction(node.id, SemanticsAction.tap);
    await tester.pumpAndSettle();
  }

  testWidgets('the close button of What\'s new closes the sheet', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'barechat',
      version: '0.7.1',
      buildNumber: '1',
      buildSignature: '',
    );
    await pump(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute<void>(builder: (_) => const WhatsNewSheet()),
          ),
          child: const Text('open'),
        ),
      ),
    );
    await tester.tap(find.byType(TextButton));
    await tester.pumpAndSettle();
    await press(tester, WhatsNewIds.close);
    expect(find.byType(WhatsNewSheet), findsNothing);
    handle.dispose();
  });

  testWidgets('the copy buttons of room settings copy', (tester) async {
    final handle = tester.ensureSemantics();
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    await pump(
      tester,
      Scaffold(
        body: SingleChildScrollView(
          child: RoomNameTopicForm(
            initialName: 'Name',
            initialTopic: 'Topic',
            alias: null,
            roomId: '!room:example.org',
            onSave: (_, _) async {},
            saving: false,
          ),
        ),
      ),
    );
    for (final id in [
      RoomSettingsIds.copyRoomName,
      RoomSettingsIds.copyRoomId,
      RoomSettingsIds.copyTopic,
    ]) {
      await press(tester, id);
    }
    expect(copied, ['Name', '!room:example.org', 'Topic']);
    handle.dispose();
  });

  test('no button in lib loses its action to excludeSemantics', () {
    final broken = <String>[];
    for (final file in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      final source = file.readAsStringSync();
      for (final start in RegExp(r'\bSemantics\(').allMatches(source)) {
        var depth = 1;
        var end = start.end;
        while (depth > 0 && end < source.length) {
          if (source[end] == '(') depth++;
          if (source[end] == ')') depth--;
          end++;
        }
        final call = source.substring(start.start, end);
        final child = call.indexOf('child:');
        if (child < 0) continue;
        final own = call.substring(0, child);
        if (own.contains('excludeSemantics: true') &&
            own.contains('button: true') &&
            !own.contains('onTap:') &&
            !own.contains('onLongPress:') &&
            RegExp('onPressed:|onTap:').hasMatch(call.substring(child))) {
          final line = '\n'.allMatches(source.substring(0, start.start)).length;
          broken.add('${file.path}:${line + 1}');
        }
      }
    }
    expect(broken, isEmpty, reason: 'give the Semantics its own onTap');
  });
}
