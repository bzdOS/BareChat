// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// purpose: English [L10n] for tests that call notification builders directly
//   (they take the strings as an argument; no BuildContext exists there).
//   Call [loadEnL10n] from setUpAll before using [enL10n].
import 'dart:ui' show Locale;

import 'package:barechat/l10n/l10n.dart';

late L10n enL10n;

Future<void> loadEnL10n() async {
  enL10n = await L10n.delegate.load(const Locale('en'));
}
