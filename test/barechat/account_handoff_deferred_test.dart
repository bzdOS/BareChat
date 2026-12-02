// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Adding an account while the current one's server is unreachable sat 30 s on
// the splash. The displaced account's store is opened by a synchronous native
// call on the UI isolate; addAccount must not start that before the new
// account's first sync. Source guard: the real path needs two live servers.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final src = File('lib/barechat/app/account_manager.dart').readAsStringSync();

  test('addAccount hands off through the first-sync wait, not directly', () {
    expect(src, contains('unawaited(_startBackgroundSessionAfterFirstSync(handoffUserId));'));
    expect(src, isNot(contains('unawaited(_startBackgroundSessionForUserId(handoffUserId));')));
  });

  test('the wait is bounded and falls back to starting anyway', () {
    final i = src.indexOf('Future<void> _startBackgroundSessionAfterFirstSync');
    final body = src.substring(i, src.indexOf('Future<void> _startBackgroundSessionForUserId', i));
    expect(body, contains('.timeout(const Duration(seconds: 20))'));
    expect(body, contains('await _startBackgroundSessionForUserId(userId);'));
  });
}
