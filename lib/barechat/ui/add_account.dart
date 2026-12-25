// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter/material.dart';

/// The login route in add-account mode. Always reached with `context.push`, so
/// the screen the user came from stays underneath and Back returns to it with
/// the current account still active. Sign-in after a logout or on first
/// launch uses plain `/bc/login` and replaces the stack.
const addAccountRoute = '/bc/login?add=1';

/// Width from which a picker opens as a centred dialog instead of a bottom
/// sheet: a sheet spans the whole width of a desktop window.
const double wideSheetBreakpoint = 840;

/// Shows [builder] as a bottom sheet on a phone and as a dialog of at most
/// 420 px on a wide screen. The builder gets a context whose Navigator.pop
/// closes whichever one was shown.
Future<T?> showAdaptiveSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
}) {
  if (MediaQuery.sizeOf(context).width >= wideSheetBreakpoint) {
    return showDialog<T>(
      context: context,
      builder: (ctx) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: SingleChildScrollView(child: builder(ctx)),
        ),
      ),
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    builder: (ctx) => SingleChildScrollView(child: builder(ctx)),
  );
}
