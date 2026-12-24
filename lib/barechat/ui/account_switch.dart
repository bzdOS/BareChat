// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';

/// The route shown while one account's core is replaced by another's.
const accountSwitchingRoute = '/bc/switching';

/// Every screen of the account that is leaving is gone when this returns: the
/// route replaces the whole stack, and two frames dispose what was on it.
Future<void> _leaveScreens(GoRouter? router) async {
  if (router == null) return;
  router.go(accountSwitchingRoute);
  await WidgetsBinding.instance.endOfFrame;
  await WidgetsBinding.instance.endOfFrame;
}

/// Rebuilds every screen from nothing at [location].
Future<void> goFresh(GoRouter router, String location) async {
  await _leaveScreens(router);
  router.go(location);
}

/// The one way the person moves to another account. Nothing of the leaving
/// account stays to be tapped: its screens go first, then its core. A switch
/// that fails brings the previous account back whole and says so.
///
/// [reopen] also reopens the active account, for a sign-in that was given up
/// after its core had already replaced that account's.
Future<void> switchAccountFromUi(
  BuildContext context,
  int index, {
  bool reopen = false,
  String? done,
}) async {
  final accounts = AccountManager();
  final previous = accounts.activeIndex;
  if (index == previous && !reopen) return;
  final router = GoRouter.maybeOf(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final l10n = L10n.of(context);
  await _leaveScreens(router);
  Object? failure;
  try {
    await accounts.switchTo(index);
  } catch (e) {
    failure = e;
    if (index != previous) {
      try {
        await accounts.switchTo(previous);
      } catch (again) {
        debugPrint('the previous account did not reopen either: $again');
      }
    }
  }
  router?.go(BareChatBackend().isLoggedIn ? '/bc/rooms' : '/bc/login');
  final kept = accounts.takeKeptFiles();
  final said = failure != null
      ? l10n.userSettingsCouldNotSwitchAccount(friendlyError(failure, l10n))
      : kept > 0
      ? l10n.accountSwitchKeptFiles(kept)
      : done;
  if (said != null) {
    messenger?.showSnackBar(SnackBar(content: Text(said)));
  }
}

class BCAccountSwitching extends StatelessWidget {
  const BCAccountSwitching({super.key});

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    child: Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(L10n.of(context).accountSwitching),
          ],
        ),
      ),
    ),
  );
}
