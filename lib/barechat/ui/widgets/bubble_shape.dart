// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_SHAPE
/// purpose: The shape every message bubble shares: corner radius with the
/// tail corner, inner padding, maximum width and shadow. The room chat's
/// bubble and the agent chat's bubble both draw from here, so a bubble looks
/// the same in both and a settings change (bubble radius, compact mode)
/// reaches both.
// END_BUBBLE_SHAPE
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:flutter/widgets.dart';

/// Corner radius from the bubble-radius setting; 0 (unset) means 12.
double bubbleRadius() {
  final r = AppState().doubleOf(SettingKeys.bubbleRadius);
  return r == 0 ? 12.0 : r;
}

/// The rounded shape with the small tail corner at the bottom on the sender's
/// side: right for an outgoing bubble, left for an incoming one.
BorderRadius bubbleCorners({required bool outgoing, double? radius}) =>
    BorderRadius.circular(radius ?? bubbleRadius()).copyWith(
      bottomRight: outgoing ? const Radius.circular(2) : null,
      bottomLeft: !outgoing ? const Radius.circular(2) : null,
    );

/// Inner padding of a text bubble: 12, or 6 in compact mode.
double bubbleInset() => AppState().boolOf(SettingKeys.compactMode) ? 6.0 : 12.0;

/// A bubble is at most this wide: three quarters of the screen.
double bubbleMaxWidth(BuildContext context) =>
    MediaQuery.sizeOf(context).width * 0.75;

/// Fixed on purpose: a neutral black drop shadow.
final List<BoxShadow> bubbleShadow = [
  BoxShadow(
    color: BCTokens.dark.scrim.withValues(alpha: 15 / 255),
    blurRadius: 4,
    offset: const Offset(0, 1),
  ),
];
