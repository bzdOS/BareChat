// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The Russian texts of the agent without an account. Its own file: the
// deferred `ru` library does not load in a test that runs after widget tests.
import 'dart:ui' show Locale;

import 'package:barechat/l10n/l10n.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the Russian texts of the signed-out agent are there', () async {
    final ru = await L10n.delegate.load(const Locale('ru'));
    expect(ru.loginOpenAgentTooltip, isNotEmpty);
    expect(ru.agentHomeSignedOutNote, contains('Matrix'));
  });
}
