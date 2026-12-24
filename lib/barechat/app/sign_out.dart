// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// MODULE: lib/barechat/app/sign_out.dart
// PURPOSE: leaving the current account, the same for every screen that does it.
// SCOPE: server and store (BareChatBackend.signOut), trace event, account list.
// INTENT: the order of these steps lives here and nowhere else.
// END_AI_HEADER

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/app/account_drafts.dart';
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/perf_trace.dart';

// START_SIGN_OUT_ACCOUNT
// purpose: sign the current account out and drop it from the app.
// input: cause (the trace event's parameter).
// output: false when the server did not confirm that the session ended, so the
//   screen can say so; the device is signed out either way.
// END_SIGN_OUT_ACCOUNT
Future<bool> signOutAccount(String cause) async {
  final backend = BareChatBackend();
  // Read before the sign-out clears it.
  final userId = backend.userId;
  await AppState().endLiveSessions();
  final ended = await backend.signOut();
  if (userId != null) AccountDrafts.forget(userId);
  PerfTrace.authEvent('logout_done', param: cause);
  if (userId != null) await AccountManager().removeAccountByUserId(userId);
  return ended;
}
