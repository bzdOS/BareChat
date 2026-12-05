// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-081: a held or repeated Enter never sends a partial composer line,
// and a line whose characters are still on their way from the platform text
// input when Enter is pressed is sent whole, once (Linux desktop: key events
// reach the framework ahead of the text the input method commits for them).
import 'dart:convert';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'b3_chat_view_harness.dart';

class _SendRecorder extends B3ChatBackend {
  final sent = <String>[];
  @override
  Future<String?> sendMessage(String roomId, String body, {String? sendToken}) async {
    sent.add((jsonDecode(body) as Map)['body'] as String);
    return '\$sent${sent.length}';
  }
}

const _keys = <String, LogicalKeyboardKey>{
  'h': LogicalKeyboardKey.keyH,
  'e': LogicalKeyboardKey.keyE,
  'l': LogicalKeyboardKey.keyL,
  'o': LogicalKeyboardKey.keyO,
  ' ': LogicalKeyboardKey.space,
  'f': LogicalKeyboardKey.keyF,
  'r': LogicalKeyboardKey.keyR,
  'm': LogicalKeyboardKey.keyM,
  'B': LogicalKeyboardKey.keyB,
};

TextEditingController _composer(WidgetTester tester) =>
    tester.widget<EditableText>(find.byType(EditableText).last).controller;

/// The platform text input commits [chars] after the current text.
Future<void> _commit(WidgetTester tester, String chars) async {
  final c = _composer(tester);
  final text = c.text + chars;
  tester.testTextInput.updateEditingValue(
    TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    ),
  );
  await tester.pump();
}

/// The framework sees the key events of [chars] (no text yet).
Future<void> _keyEvents(WidgetTester tester, String chars) async {
  for (final ch in chars.split('')) {
    await tester.sendKeyDownEvent(_keys[ch]!, character: ch);
    await tester.sendKeyUpEvent(_keys[ch]!);
  }
}

void main() {
  late _SendRecorder backend;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
    await BareChatBackend().init();
  });

  setUp(() {
    backend = _SendRecorder();
  });

  Future<void> open(WidgetTester tester) async {
    RecordPlatform.instance = B3NoopRecordPlatform();
    BareChatBackend.injectTestBackend(backend);
    addTearDown(BareChatBackend.resetBackend);
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        // The app theme floats snackbars; the "sent" toast needs it.
        theme: ThemeData(
          snackBarTheme: const SnackBarThemeData(
            behavior: SnackBarBehavior.floating,
          ),
        ),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: '!r:localhost'),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    await tester.tap(find.byType(EditableText).last);
    await tester.pump();
  }

  testWidgets('held Enter (key repeat) sends the whole line once, never a part', (
    tester,
  ) async {
    await open(tester);
    await _commit(tester, 'hello from B');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    for (var i = 0; i < 5; i++) {
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
    }
    // Text typed while the repeats still arrive (the late key-up case).
    await _commit(tester, 'h');
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
    await _commit(tester, 'ello from B');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(seconds: 1));
    expect(backend.sent, ['hello from B', 'hello from B']);
    expect(_composer(tester).text, '');
  });

  testWidgets('repeated send action sends the line once and never a part', (
    tester,
  ) async {
    await open(tester);
    await _commit(tester, 'hello from B');
    for (var i = 0; i < 4; i++) {
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pump();
    }
    await tester.pump(const Duration(seconds: 1));
    expect(backend.sent, ['hello from B']);
    expect(_composer(tester).text, '');
  });

  testWidgets('Enter pressed before the text of its line arrives sends the whole line once', (
    tester,
  ) async {
    await open(tester);
    const line = 'hello from B';
    // Burst: the framework sees every key event of the line and the Return
    // while the input method has committed only the first character so far.
    await _keyEvents(tester, line);
    await _commit(tester, 'h');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    // The rest of the commits arrive afterwards.
    for (final ch in line.substring(1).split('')) {
      await _commit(tester, ch);
    }
    await tester.pump(const Duration(seconds: 1));
    expect(backend.sent, [line], reason: 'whole line, once');
    expect(_composer(tester).text, '', reason: 'nothing left over');
  });

  testWidgets('two lines typed back to back with lagging text go out whole, in order', (
    tester,
  ) async {
    await open(tester);
    const line = 'hello from B';
    await _keyEvents(tester, line);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await _keyEvents(tester, line);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    for (final ch in line.split('')) {
      await _commit(tester, ch);
    }
    for (final ch in line.split('')) {
      await _commit(tester, ch);
    }
    await tester.pump(const Duration(seconds: 1));
    expect(backend.sent, [line, line]);
    expect(_composer(tester).text, '');
  });

  testWidgets('Enter with a key event whose text never arrives still sends after a short wait', (
    tester,
  ) async {
    await open(tester);
    await _commit(tester, 'ab');
    // A printable key the input method swallows (no text ever commits).
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyH, character: 'h');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyH);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(seconds: 1));
    expect(backend.sent, ['ab']);
  });
}
