// SPDX-FileCopyrightText: 2019-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// A fresh [BareChatBackend] that has never been init()ed must answer the
/// session question rather than throw.
///
/// Measured on the Windows guest (the Windows guest run): `routes.dart`'s root redirect
/// evaluates `bc.isLoggedIn` to decide between `/bc/rooms` and `/bc/login`.
/// `_auth` was declared `late` and is only assigned inside `init()`, so a read
/// that lands before init -- the window `AccountManager.beginAddAccount`
/// opens by calling `init()` with a fresh store path, and which any
/// cold start walks through -- threw
/// `LateInitializationError: Field '_auth' has not been initialized`,
/// out of `main()` and took the whole app down before it ever painted.
///
/// The getter is the fix, not the caller: `false` is the honest answer for
/// "no backend yet", and every other reading of these three getters has the
/// same shape, so all three are guarded together.
library;

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // A backend that was never init()ed: the singleton is reset so nothing from
  // a previous test leaves `_backend` set.
  setUp(BareChatBackend.resetBackend);
  tearDown(BareChatBackend.resetBackend);

  group('BareChatBackend before init(): ', () {
    test('isLoggedIn is false and does not throw', () {
      expect(BareChatBackend().isLoggedIn, isFalse);
    });

    test('userId is null and does not throw', () {
      expect(BareChatBackend().userId, isNull);
    });

    test('homeserver is null and does not throw', () {
      expect(BareChatBackend().homeserver, isNull);
    });

    test('isInitialized is false while isLoggedIn still answers', () {
      // The distinction the redirect relies on: "not initialised" and
      // "not logged in" are both falsy, and neither is an exception.
      final bc = BareChatBackend();
      expect(bc.isInitialized, isFalse);
      expect(bc.isLoggedIn, isFalse);
    });
  });
}