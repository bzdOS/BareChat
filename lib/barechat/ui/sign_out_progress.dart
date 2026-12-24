// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// MODULE: lib/barechat/ui/sign_out_progress.dart
// PURPOSE: what the person sees while the account is being signed out.
// SCOPE: a modal note over the whole app around signOutAccount.
// INTENT: the server is asked first and may take seconds; the screen says so
//   and takes no other action meanwhile.
// END_AI_HEADER

import 'dart:async';

import 'package:barechat/barechat/app/outgoing_files.dart';
import 'package:barechat/barechat/app/sign_out.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show DialogIds;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';

/// A sign-out quicker than this shows nothing: a note that flashes by is noise.
const _kShowNoteAfter = Duration(milliseconds: 300);

// START_SIGN_OUT_WITH_PROGRESS
// purpose: signOutAccount with the app closed to taps from the first moment and
//   a note, that cannot be dismissed, once the wait is noticeable.
// input: context of the screen that was asked to sign out; cause as in
//   signOutAccount.
// output: what signOutAccount answered.
// END_SIGN_OUT_WITH_PROGRESS
Future<bool> signOutWithProgress(BuildContext context, String cause) async {
  final label = L10n.of(context).signingOut;
  final navigator = Navigator.of(context, rootNavigator: true);
  // Removed by itself, not popped: the sign-out may move the app to another
  // page, and a pop would then close whatever is on top.
  final route = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    // The scrim comes with the note.
    barrierColor: Colors.transparent,
    useSafeArea: false,
    builder: (_) => PopScope(canPop: false, child: _SigningOutNote(label)),
  );
  navigator.push(route);
  try {
    return await signOutAccount(cause);
  } finally {
    if (route.isActive) navigator.removeRoute(route);
  }
}

// START_SIGNING_OUT_NOTE
// purpose: nothing at first, then the dimmed screen with the note.
// END_SIGNING_OUT_NOTE
class _SigningOutNote extends StatefulWidget {
  const _SigningOutNote(this.label);

  final String label;

  @override
  State<_SigningOutNote> createState() => _SigningOutNoteState();
}

class _SigningOutNoteState extends State<_SigningOutNote> {
  late final Timer _timer;
  bool _shown = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer(_kShowNoteAfter, () => setState(() => _shown = true));
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_shown) return const SizedBox.expand();
    return ColoredBox(
      color: Colors.black54,
      child: AlertDialog(
        content: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(width: 16),
            Flexible(
              child: Semantics(
                identifier: DialogIds.signingOut,
                child: Text(widget.label),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// What is asked before signing out; files still being sent are named, since
/// signing out erases the store they are in.
String logoutQuestion(L10n l10n, [String? question]) {
  final asked = question ?? l10n.areYouSureYouWantToLogout;
  final n = OutgoingFiles.unsent;
  return n == 0 ? asked : '$asked\n\n${l10n.logoutDiscardsFiles(n)}';
}
