// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/devtools/input_trace.dart';
import 'package:barechat/barechat/features/focus_trace.dart';
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<String> lines;

  setUp(() {
    lines = <String>[];
    InputTrace.testSink = lines.add;
  });

  tearDown(() {
    FocusTrace.resetForTest();
    InputTrace.resetForTest();
    TextInput.setChannel(SystemChannels.textInput);
  });

  Future<TextEditingController> pumpField(WidgetTester tester) async {
    final c = TextEditingController();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: TextField(controller: c, autofocus: true)),
      ),
    );
    return c;
  }

  testWidgets('switch off: nothing installed, nothing printed', (tester) async {
    InputTrace.enabledOverride = false;
    expect(InputTrace.installHardwareKeys(), isFalse);
    FocusTrace.install();
    TextInput.setChannel(
      MethodChannel(
        'flutter/textinput',
        const JSONMethodCodec(),
        InputTraceMessenger(tester.binding.defaultBinaryMessenger),
      ),
    );
    final c = await pumpField(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.enterText(find.byType(TextField), 'secretword');
    await tester.pump();
    expect(c.text, 'secretword');
    expect(lines.where((l) => l.contains('INPUTTRACE')), isEmpty);
  });

  testWidgets('switch on: lines for keys, text input and focus, no text', (
    tester,
  ) async {
    InputTrace.enabledOverride = true;
    expect(InputTrace.installHardwareKeys(), isTrue);
    FocusTrace.install();
    TextInput.setChannel(
      MethodChannel(
        'flutter/textinput',
        const JSONMethodCodec(),
        InputTraceMessenger(tester.binding.defaultBinaryMessenger),
      ),
    );
    final c = await pumpField(tester);
    await tester.showKeyboard(find.byType(TextField));
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.enterText(find.byType(TextField), 'secretword');
    await tester.pump();

    // Delivery is intact: the hook did not swallow the engine's call.
    expect(c.text, 'secretword');

    expect(lines, everyElement(startsWith('INPUTTRACE ')));
    expect(lines.where((l) => l.contains(' key #')), isNotEmpty);
    expect(lines.where((l) => l.contains(' out TextInput.')), isNotEmpty);
    expect(
      lines.where((l) => l.contains(' in TextInputClient.updateEditingState')),
      isNotEmpty,
    );
    expect(lines.where((l) => l.contains(' focus node=')), isNotEmpty);
    expect(
      lines.where((l) => l.contains('len=10')),
      isNotEmpty,
      reason: 'text length is reported',
    );
    for (final l in lines) {
      expect(l.contains('secretword'), isFalse, reason: l);
      expect(l.contains('secret'), isFalse, reason: l);
    }
    // ignore: avoid_print
    print(lines.take(5).join('\n'));
  });

  // REQ-PLAT-064
  Future<(TextEditingController, FocusNode)> pumpComposer(
    WidgetTester tester,
  ) async {
    TextInput.setChannel(
      MethodChannel(
        'flutter/textinput',
        const JSONMethodCodec(),
        InputTraceMessenger(tester.binding.defaultBinaryMessenger),
      ),
    );
    final c = TextEditingController();
    final f = FocusNode();
    addTearDown(c.dispose);
    addTearDown(f.dispose);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: BCInputBar(
              controller: c,
              focusNode: f,
              onSend: () {},
              onPickMedia: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (c, f);
  }

  testWidgets('composer focus attaches and unfocus detaches, same client', (
    tester,
  ) async {
    InputTrace.enabledOverride = true;
    final (_, f) = await pumpComposer(tester);
    f.requestFocus();
    await tester.pumpAndSettle();
    final attach = lines.where((l) => l.contains('out TextInput.setClient'));
    expect(attach, isNotEmpty);
    final id = RegExp(r'client=(\d+)').firstMatch(attach.last)!.group(1)!;
    expect(attach.last, contains('trigger=focus'));
    f.unfocus();
    await tester.pumpAndSettle();
    final detach = lines.where((l) => l.contains('out TextInput.clearClient'));
    expect(detach, isNotEmpty);
    expect(detach.last, contains('client=$id '));
    expect(detach.last, contains('trigger=focus'));
  });

  testWidgets('composer render lines carry lengths, never the text', (
    tester,
  ) async {
    InputTrace.enabledOverride = true;
    final (_, f) = await pumpComposer(tester);
    f.requestFocus();
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'qzx');
    await tester.pumpAndSettle();
    final comp = lines.where((l) => l.contains(' composer len=')).toList();
    expect(comp.any((l) => l.contains('len=3 sel=3..3 focus=true')), isTrue);
    final n = comp.length;
    await tester.pump();
    expect(
      lines.where((l) => l.contains(' composer len=')).length,
      n,
      reason: 'steady state does not repeat',
    );
    for (final l in lines) {
      expect(l.contains('qz'), isFalse, reason: l);
      expect(l.contains('zx'), isFalse, reason: l);
    }
    for (final l in comp) {
      expect(
        RegExp('[qzx]').hasMatch(
          l.replaceFirst(RegExp(r'^INPUTTRACE \d+ composer len='), ''),
        ),
        isFalse,
        reason: l,
      );
    }
  });

  testWidgets('composer: switch off emits nothing', (tester) async {
    InputTrace.enabledOverride = false;
    final (_, f) = await pumpComposer(tester);
    f.requestFocus();
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'qzx');
    await tester.pumpAndSettle();
    f.unfocus();
    await tester.pumpAndSettle();
    expect(lines.where((l) => l.contains('INPUTTRACE')), isEmpty);
  });
}
