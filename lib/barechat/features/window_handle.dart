// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter/services.dart';

/// REQ-PLAT: exposes the native top-level window handle (X11 window id on
/// Linux) so it can be handed to xdg-desktop-portal as `parent_window`,
/// constraining the portal's file chooser dialog to the app window.
class WindowHandle {
  WindowHandle._();

  static const MethodChannel _channel = MethodChannel('im.barechat/window_handle');

  /// Returns the parent-window string for xdg-desktop-portal (e.g.
  /// "x11:<hex>"), or null when unavailable (Wayland, or before the window
  /// is realized).
  static Future<String?> getLinuxParentWindow() async {
    try {
      final result = await _channel.invokeMethod<String>('getXid');
      return result;
    } catch (_) {
      return null;
    }
  }
}
