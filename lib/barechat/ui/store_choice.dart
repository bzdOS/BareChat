// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/barechat/ui/store_choice
// purpose: The one way a switch or a picker stores what was chosen: the screen
//   already shows the new value, the write follows, and a refused write is
//   said in words.
// END_AI_HEADER
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';

// START_STORE_CHOICE
/// purpose: Run [store] for a choice the screen already shows. Never await it
///   before redrawing: a loaded phone takes seconds to write.
/// input: store - false or an exception means nothing was stored; revert - puts
///   back a value the screen holds itself (a model that holds it reverts on
///   its own).
/// output: whether the choice was stored.
/// sideEffects: a snack bar when the write was refused.
Future<bool> storeChoice(
  BuildContext context,
  Future<bool> Function() store, {
  VoidCallback? revert,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final text = L10n.of(context).failedToSaveChanges;
  var stored = false;
  try {
    stored = await store();
  } catch (e) {
    debugPrint('store choice failed: $e');
  }
  if (!stored) {
    revert?.call();
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }
  return stored;
}

// END_STORE_CHOICE
