// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// purpose: The core answers a failed call (a null native handle among them,
// since the core's null-handle guard) with {"error": "..."} where the success
// answer is a list or an object. decodeCoreJson is the one place that turns
// such an answer into a CoreError; the template and generated wrappers no
// longer decode core JSON themselves.
import 'dart:io';

import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a list and an object decode unchanged', () {
    expect(decodeCoreJson('[{"a":1}]'), [
      {'a': 1}
    ]);
    expect(decodeCoreJson('{"rooms":[]}'), {'rooms': []});
    expect(decodeCoreJson('{}'), isEmpty);
  });

  test('the null-handle answer becomes a CoreError, not a cast error', () {
    const answer = '{"error":"null client handle"}';
    expect(() => decodeCoreJson(answer) as List, throwsA(isA<CoreError>()));
    expect(() => decodeCoreJson(answer) as Map<String, dynamic>,
        throwsA(isA<CoreError>()));
    try {
      decodeCoreJson(answer);
      fail('must throw');
    } on CoreError catch (e) {
      expect(e.message, 'null client handle');
    }
  });

  test('the text keeps the Exception shape and honours the what prefix', () {
    expect(() => decodeCoreJson('{"error":"boom"}'),
        throwsA(predicate((e) => e.toString() == 'Exception: boom')));
    expect(() => decodeCoreJson('{"error":"boom"}', what: 'Login'),
        throwsA(predicate((e) => e.toString() == 'Exception: Login failed: boom')));
  });

  test('a list is never mistaken for an error', () {
    expect(decodeCoreJson('[{"error":"x"}]'), isA<List>());
  });

  test('no template or generated site decodes a core error by hand', () {
    for (final path in [
      'scripts/ffi_overrides.tpl.dart',
      'lib/barechat/backend/rust_sdk_backend.dart',
    ]) {
      final src = File(path).readAsStringSync();
      expect(
        RegExp(r"containsKey\('error'\)\)\s*throw Exception\(").hasMatch(src),
        isFalse,
        reason: '$path throws a hand-built Exception on an error answer; '
            'use decodeCoreJson',
      );
    }
  });
}
