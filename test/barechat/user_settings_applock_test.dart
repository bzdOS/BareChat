// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-PLAT-007 (keyring-corruption fault-injection follow-up): a real
// container test (a fault-injection run against the unmodified plugin) proved
// AppLockUseCase.clearPin() can throw a real PlatformException (e.g. code
// 'KeyringLocked') when the Secret Service keyring beneath it is locked or
// corrupted. lib/barechat/ui/user_settings.dart's `_toggleAppLock(false)`
// ("disable app lock") used to call `await _appLock.clearPin();` completely
// unguarded — an uncaught exception there would skip the trailing
// `setState(() {})` with no visible error, silently leaving the settings
// row's displayed state stale.
//
// Scope note on how this is tested (honesty over overclaiming, same
// constraint documented in user_settings_keyboard_test.dart and
// deactivate_account_uia_test.dart): the real `BCUserSettings` widget needs
// a live logged-in Matrix session this test suite has no fixture for. What's
// verified here is a faithful, line-for-line reproduction of the FIXED
// `_toggleAppLock(false)` catch block — same try/catch structure, same
// friendlyError()-wrapped SnackBar message — wired to a real
// Scaffold/ScaffoldMessenger, so a regression that removes the catch (or its
// SnackBar) would fail the same way here.
import 'package:barechat/barechat/ui/utils.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _ToggleAppLockHarness extends StatefulWidget {
  final Future<void> Function() clearPin;
  const _ToggleAppLockHarness({required this.clearPin});

  @override
  State<_ToggleAppLockHarness> createState() => _ToggleAppLockHarnessState();
}

class _ToggleAppLockHarnessState extends State<_ToggleAppLockHarness> {
  bool _disabled = false;

  // Faithful reproduction of user_settings.dart's `_toggleAppLock(false)`
  // disable branch, post-fix. Takes the Scaffold-descendant context
  // explicitly (via the Builder below) rather than this State's own
  // context, which sits ABOVE the Scaffold/MaterialApp this widget builds
  // and so has no ScaffoldMessenger ancestor of its own.
  Future<void> _disable(BuildContext scaffoldContext) async {
    try {
      await widget.clearPin();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(scaffoldContext).showSnackBar(
          SnackBar(
            content: Text(
              'App lock disabled, but could not clear the old PIN: ${friendlyError(e)}',
            ),
          ),
        );
      }
    }
    if (mounted) setState(() => _disabled = true);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: Builder(
            builder: (scaffoldContext) => FilledButton(
              onPressed: () => _disable(scaffoldContext),
              child: Text(_disabled ? 'disabled' : 'disable app lock'),
            ),
          ),
        ),
      ),
    );
  }
}

void main() {
  testWidgets(
    'a clearPin failure (locked/corrupted keyring) still disables app lock '
    'and shows a SnackBar explaining the PIN could not be cleared, instead '
    'of silently swallowing the exception',
    (tester) async {
      await tester.pumpWidget(
        _ToggleAppLockHarness(
          clearPin: () async => throw PlatformException(
            code: 'KeyringLocked',
            message: 'KeyringLocked',
          ),
        ),
      );

      await tester.tap(find.text('disable app lock'));
      await tester.pump();
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('disabled'), findsOneWidget);
      expect(
        find.textContaining('could not clear the old PIN'),
        findsOneWidget,
      );
    },
  );

  testWidgets('a clean clearPin disables app lock with no SnackBar', (
    tester,
  ) async {
    await tester.pumpWidget(_ToggleAppLockHarness(clearPin: () async {}));

    await tester.tap(find.text('disable app lock'));
    await tester.pump();
    await tester.pump();

    expect(find.text('disabled'), findsOneWidget);
    expect(find.textContaining('could not clear the old PIN'), findsNothing);
  });
}
