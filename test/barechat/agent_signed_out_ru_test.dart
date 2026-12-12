// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The Russian texts of the agent and the shell without an account. Its own file: the
// deferred `ru` library does not load in a test that runs after widget tests.
import 'dart:ui' show Locale;

import 'package:barechat/l10n/l10n.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the Russian texts of the signed-out agent are there', () async {
    final ru = await L10n.delegate.load(const Locale('ru'));
    expect(ru.loginContinueWithoutAccount, 'Продолжить без аккаунта');
    expect(ru.loginContinueWithoutAccountHint, isNotEmpty);
    expect(ru.loginLocalChatsStayNote, isNotEmpty);
    expect(ru.localHomeAddAccountHint, contains('Matrix'));
    expect(ru.localDirectoryNote, contains('Matrix'));
    expect(ru.agentSignedOutNote, contains('Matrix'));
  });
}
