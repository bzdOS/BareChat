// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter_test/flutter_test.dart';

/// The desktop exit hook can run while start-up never finished (a window
/// closed during the splash): the backend's sync use case is `late` then,
/// and a teardown that throws would leave the native client alive.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('disposing an uninitialized backend and account manager does not throw',
      () {
    expect(BareChatBackend().isInitialized, isFalse);
    expect(BareChatBackend().dispose, returnsNormally);
    expect(AccountManager().disposeBackgroundSessions, returnsNormally);
  });
}
