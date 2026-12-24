// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// The steps between the splash's frame and the app's.
library;

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:flutter/widgets.dart';

/// This process has no window that draws: nothing waits for a frame in it.
bool _noFrames = false;

/// For a start in the background (a push that wakes the engine).
void startWithoutFrames() => _noFrames = true;

@visibleForTesting
void resetFrameWaits() => _noFrames = false;

/// Returns once a frame has been built, so that the start-up work after it
/// cannot hold that frame back. Returns at once when no frame is coming:
/// a background start, frames turned off, a hidden or detached window. A
/// frame that did not come in half a second (a window started minimized) ends
/// the waiting for the rest of the process.
Future<void> frameDrawn() async {
  final binding = WidgetsBinding.instance;
  final state = binding.lifecycleState;
  if (_noFrames ||
      !binding.framesEnabled ||
      state == AppLifecycleState.hidden ||
      state == AppLifecycleState.detached) {
    return;
  }
  await binding.endOfFrame.timeout(
    const Duration(milliseconds: 500),
    onTimeout: () => _noFrames = true,
  );
}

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
