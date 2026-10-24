// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Keyboard path to the Settings entry in the room list.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('chat_list wires a Ctrl+Shift+S shortcut to open settings', () {
    final src = File('lib/barechat/ui/chat_list.dart').readAsStringSync();
    expect(src, contains('LogicalKeyboardKey.keyS'));
    expect(src, contains('isShiftPressed'));
    expect(src, contains("context.push('/bc/settings')"));
  });
}