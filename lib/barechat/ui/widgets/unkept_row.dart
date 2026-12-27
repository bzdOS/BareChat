// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter/widgets.dart';

/// purpose: a row of a list the user reorders by hand. Such a list has no
///   `addAutomaticKeepAlives`, so the request to keep the row stops here: a
///   row that left the screen is dropped, never kept without a layout.
/// input: [key] is the key the list tells its rows apart by.
class BCUnkeptRow extends StatelessWidget {
  const BCUnkeptRow({required Key super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      NotificationListener<KeepAliveNotification>(
        onNotification: (_) => true,
        child: child,
      );
}
