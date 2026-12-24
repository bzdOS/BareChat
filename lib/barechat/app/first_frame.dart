// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// The steps between the splash's frame and the app's.
library;

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:flutter/widgets.dart';

/// Returns once a frame has been built, so that the start-up work after it
/// cannot hold that frame back. A window that draws no frames (started
/// hidden) goes on after half a second.
Future<void> frameDrawn() => WidgetsBinding.instance.endOfFrame.timeout(
  const Duration(milliseconds: 500),
  onTimeout: () {},
);

/// The first text of a process loads the system's fonts (fontconfig on Linux),
/// tens of milliseconds on the window's thread: paid here, between frames, and
/// not inside the frame that builds the chat list.
void loadFonts() {
  for (final family in <String>[BCTokens.fontText, BCTokens.fontMono]) {
    TextPainter(
        text: TextSpan(
          text: 'Aa Яя 0',
          style: TextStyle(fontFamily: family),
        ),
        textDirection: TextDirection.ltr,
      )
      ..layout()
      ..dispose();
  }
}
