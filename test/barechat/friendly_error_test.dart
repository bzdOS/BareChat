// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// friendlyError reads the core's own classification (the "kind" of the job and
// sync poll error JSON, `errcode_kind` in native/barechat_core/src/lib.rs) and
// keeps the old text matching for an error the core did not classify.
import 'package:barechat/barechat/domain/core_error_kind.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart' show CoreError;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final byKind = {
    CoreErrorKind.wrongPassword: 'Wrong password — please try again',
    CoreErrorKind.forbidden: 'You don\'t have permission to do that',
    CoreErrorKind.sessionExpired: 'Session expired — please sign in again',
    CoreErrorKind.unrecognized: 'This server doesn\'t support that yet',
    CoreErrorKind.notFound: 'Not found',
    CoreErrorKind.limitExceeded: 'Rate limited — slow down',
    CoreErrorKind.userInUse: 'This username is taken',
    CoreErrorKind.timeout: 'Request timed out',
  };

  test('every kind maps to its sentence whatever the text says', () {
    for (final e in byKind.entries) {
      expect(friendlyError(CoreError('opaque', kind: e.key)), e.value,
          reason: '${e.key}');
    }
  });

  test('the kind wins over a conflicting text', () {
    expect(
      friendlyError(CoreError('M_FORBIDDEN: x', kind: CoreErrorKind.notFound)),
      'Not found',
    );
  });

  test('without a kind only the network and timeout words of the text decide', () {
    final byText = {
      'SocketException: x': 'Network error — check your connection',
      'request timeout': 'Request timed out',
    };
    for (final e in byText.entries) {
      expect(friendlyError(Exception(e.key)), e.value, reason: e.key);
      expect(friendlyError(CoreError(e.key)), e.value, reason: 'CoreError ${e.key}');
    }
  });

  test('a Matrix errcode in the text of an unclassified error is not read by Dart', () {
    for (final m in [
      'M_FORBIDDEN: Wrong password', 'M_UNKNOWN_TOKEN', 'M_UNRECOGNIZED',
      'M_NOT_FOUND', 'M_LIMIT_EXCEEDED', 'M_USER_IN_USE',
    ]) {
      expect(friendlyError(Exception(m)), 'Exception: $m', reason: m);
      expect(friendlyError(CoreError(m)), 'Exception: $m', reason: 'CoreError $m');
    }
  });

  test('an unclassified error is shown as its text', () {
    expect(friendlyError(Exception('something odd')), 'Exception: something odd');
  });

  test('an unreachable kind does not hide the text', () {
    expect(
      friendlyError(CoreError('Connection refused', kind: CoreErrorKind.unreachable)),
      'Exception: Connection refused',
    );
  });

  test('the poll answer carries the kind into the error', () {
    final e = CoreError.fromPoll({'error': 'M_NOT_FOUND: gone', 'kind': 'not_found'},
        action: 'GetMessages');
    expect(e.kind, CoreErrorKind.notFound);
    expect(e.message, 'GetMessages failed: M_NOT_FOUND: gone');
    expect(CoreError.fromPoll({'error': 'x'}).kind, isNull);
    expect(CoreError.fromPoll({'error': 'x'}).message, 'x');
  });
}
