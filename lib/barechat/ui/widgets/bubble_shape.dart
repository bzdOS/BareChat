// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_SHAPE
/// purpose: The shape every message bubble shares: corner radius, inner
/// padding, maximum width, fill, outline and shadow. The room chat's
/// bubble and the agent chat's bubble both draw from here, so a bubble looks
/// the same in both and a settings change (bubble radius, compact mode)
/// reaches both.
// END_BUBBLE_SHAPE
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:flutter/widgets.dart';

/// Corner radius from the bubble-radius setting.
double bubbleRadius() => AppState().doubleOf(SettingKeys.bubbleRadius);

/// The bubble's shape: the same radius on all four corners, no tail.
BorderRadius bubbleCorners({double? radius}) =>
    BorderRadius.circular(radius ?? bubbleRadius());

/// Inner padding of a text bubble: 12, or 6 in compact mode.
double bubbleInset() => AppState().boolOf(SettingKeys.compactMode) ? 6.0 : 12.0;

/// A bubble is at most this wide: three quarters of the screen.
double bubbleMaxWidth(BuildContext context) =>
    MediaQuery.sizeOf(context).width * 0.75;

/// Own messages sit on the soft accent, others on the surface.
Color bubbleFill(BCPalette p, {required bool outgoing}) =>
    outgoing ? p.accSoft : p.sur;

/// Design system 0.9: only incoming bubbles carry a 1px hairline.
BoxBorder? bubbleOutline(BCPalette p, {required bool outgoing}) =>
    outgoing ? null : Border.all(color: p.bd, width: 1);

/// Fixed on purpose: a neutral black drop shadow.
final List<BoxShadow> bubbleShadow = [
  BoxShadow(
    color: BCTokens.dark.scrim.withValues(alpha: 15 / 255),
    blurRadius: 4,
    offset: const Offset(0, 1),
  ),
];
