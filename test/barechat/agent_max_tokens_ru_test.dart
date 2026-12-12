// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The Russian texts of the reply limit. Its own file: the deferred `ru`
// library does not load in a test that runs after widget tests.
import 'dart:ui' show Locale;

import 'package:barechat/l10n/l10n.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the Russian texts of the limit are there', () async {
    final ru = await L10n.delegate.load(const Locale('ru'));
    expect(ru.agentMaxTokensLabel, isNotEmpty);
    expect(ru.agentErrorOutOfTokens(3000), contains('3000'));
    expect(ru.agentMaxTokensInvalid(256, 65536), contains('65536'));
  });
}
