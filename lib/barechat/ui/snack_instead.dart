// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
/// purpose: a notice with a button that acts on one thing: a file, a chat.
library;

import 'package:flutter/material.dart';

/// Shows [bar] in place of whatever notice is up or waiting. A notice with a
/// button stays until it is dealt with and the next one waits behind it: its
/// button would still act on the earlier thing.
void showInstead(ScaffoldMessengerState messenger, SnackBar bar) {
  messenger
    ..clearSnackBars()
    ..removeCurrentSnackBar()
    ..showSnackBar(bar);
}
