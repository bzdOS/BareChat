// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

class CustomScrollBehavior extends MaterialScrollBehavior {
  @override
  Set<PointerDeviceKind> get dragDevices => {
    PointerDeviceKind.touch,
    PointerDeviceKind.trackpad,
    // REQ-PLAT-016 (#2287): Flutter's own Material default drag-device set
    // is {touch, stylus, invertedStylus, trackpad} — this override used to
    // narrow that to just {touch, trackpad}, which meant dragging a chat or
    // list purely with a stylus pen (no finger touch) on an Android/iPad
    // tablet was silently ignored as a scroll gesture. Restoring these two
    // brings tablet-stylus scrolling back without touching mouse-wheel
    // scrolling (a separate PointerScrollEvent path this set never
    // governed) or anything else already covered above.
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
  };
}
