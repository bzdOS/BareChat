// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:flutter/material.dart';

/// purpose: the tint of a person's avatar and the ink on it, the same for one
///   [id] in every run and in both themes.
(Color, Color) personTint(BuildContext context, String id) {
  final hues = Theme.of(context).brightness == Brightness.dark
      ? BCTokens.huesDark
      : BCTokens.huesLight;
  final n = id.codeUnits.fold(0, (sum, unit) => (sum * 31 + unit) & 0x3fffffff);
  return hues[n % hues.length];
}
