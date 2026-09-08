// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter/material.dart';

class LinuxBackgroundController {
  static final LinuxBackgroundController _instance = LinuxBackgroundController._();
  factory LinuxBackgroundController() => _instance;
  LinuxBackgroundController._();

  AppLifecycleListener? _listener;
  bool _enabled = false;

  bool get enabled => _enabled;

  void init() {
    if (_listener != null) return;
    _enabled = true;

    _listener = AppLifecycleListener(
      onPause: _onPause,
      onDetach: _onDetach,
    );
  }

  void _onPause() {
    if (!_enabled) return;
    debugPrint('[BareChat] Linux background: app paused, keeping isolate alive');
  }

  void _onDetach() {
    if (!_enabled) return;
    debugPrint('[BareChat] Linux background: detach, keeping sync active');
  }

  void dispose() {
    _listener?.dispose();
    _listener = null;
    _enabled = false;
  }
}
