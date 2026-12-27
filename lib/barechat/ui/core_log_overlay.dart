// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_CORE_LOG_OVERLAY
/// purpose: Debug-only translucent overlay that tails the native core's log
///   on top of the running app, so a stuck loader can be explained.
// END_CORE_LOG_OVERLAY

import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/core_log_source.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// purpose: Build-time switch: true in debug and profile builds, or when the
///   app is built with `--dart-define=BC_LOG_OVERLAY=true`.
const bool coreLogOverlayEnabled =
    !kReleaseMode || bool.fromEnvironment('BC_LOG_OVERLAY');

/// purpose: Whether the overlay is on: always outside release builds; in
///   release only with the developer setting or the build define.
bool coreLogOverlayActive({
  required bool releaseMode,
  required bool devSetting,
  required bool defined,
}) => !releaseMode || devSetting || defined;

/// purpose: The developer setting, false when settings are not initialised.
bool readCoreLogOverlaySetting() {
  try {
    return AppSettings.coreLogOverlay.value;
  } catch (_) {
    return false;
  }
}

/// purpose: Core log lines newer than a sequence number, from the real backend
///   when it can provide them, else nothing.
List<CoreLogLine> pollRealCoreLog(int afterSeq) {
  final bc = BareChatBackend.screen();
  if (!bc.isAvailable) return const [];
  return bc.pollCoreLog(afterSeq);
}

/// purpose: Wraps [child] and, when [enabled], draws the core log overlay
///   above it. Everything but the toggle ignores pointer events.
class CoreLogOverlayHost extends StatelessWidget {
  /// purpose: Create the host.
  const CoreLogOverlayHost({
    super.key,
    required this.child,
    this.enabled,
    this.releaseMode = kReleaseMode,
    this.devSetting,
    this.poll = pollRealCoreLog,
    this.interval = const Duration(milliseconds: 500),
  });

  /// purpose: The app content underneath.
  final Widget child;

  /// purpose: Explicit override of whether the overlay is mounted; when null
  ///   [coreLogOverlayActive] decides.
  final bool? enabled;

  /// purpose: Whether this is a release build (injectable for tests).
  final bool releaseMode;

  /// purpose: The developer setting; null reads the real AppSettings value.
  final bool? devSetting;

  /// purpose: Source of new lines after a sequence number.
  final List<CoreLogLine> Function(int afterSeq) poll;

  /// purpose: Polling period.
  final Duration interval;

  @override
  Widget build(BuildContext context) {
    final on =
        enabled ??
        coreLogOverlayActive(
          releaseMode: releaseMode,
          devSetting: devSetting ?? readCoreLogOverlaySetting(),
          defined: const bool.fromEnvironment('BC_LOG_OVERLAY'),
        );
    if (!on) return child;
    return Stack(
      textDirection: TextDirection.ltr,
      children: [
        Positioned.fill(child: child),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: CoreLogOverlay(poll: poll, interval: interval),
        ),
      ],
    );
  }
}

/// purpose: The overlay panel itself: monospace, auto-scrolling, collapsible.
class CoreLogOverlay extends StatefulWidget {
  /// purpose: Create the panel.
  const CoreLogOverlay({super.key, required this.poll, required this.interval});

  /// purpose: Source of new lines after a sequence number.
  final List<CoreLogLine> Function(int afterSeq) poll;

  /// purpose: Polling period.
  final Duration interval;

  @override
  State<CoreLogOverlay> createState() => _CoreLogOverlayState();
}

class _CoreLogOverlayState extends State<CoreLogOverlay> {
  static const int _maxShown = 300;
  final List<CoreLogLine> _lines = [];
  final ScrollController _scroll = ScrollController();
  Timer? _timer;
  int _seq = 0;
  bool _collapsed = false;

  @override
  void initState() {
    super.initState();
    _tick();
    _timer = Timer.periodic(widget.interval, (_) => _tick());
  }

  void _tick() {
    final fresh = widget.poll(_seq);
    if (fresh.isEmpty) return;
    setState(() {
      _lines.addAll(fresh);
      _seq = fresh.last.seq;
      if (_lines.length > _maxShown) {
        _lines.removeRange(0, _lines.length - _maxShown);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final toggle = Align(
      alignment: Alignment.centerRight,
      child: Material(
        // Fixed on purpose: debug log overlay is white text on a black scrim in every theme.
        color: const Color(0x8A000000),
        child: InkWell(
          onTap: () => setState(() => _collapsed = !_collapsed),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Text(
              _collapsed ? l10n.coreLogShow : l10n.coreLogHide,
              style: const TextStyle(color: Color(0xFFFFFFFF), fontSize: 12),
            ),
          ),
        ),
      ),
    );
    return Directionality(
      textDirection: Directionality.maybeOf(context) ?? TextDirection.ltr,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          toggle,
          if (!_collapsed)
            IgnorePointer(
              child: Container(
                height: 160,
                color: const Color(0xFF000000).withValues(alpha: 0.6),
                child: ListView.builder(
                  addAutomaticKeepAlives: false,
                  controller: _scroll,
                  itemCount: _lines.length,
                  itemBuilder: (_, i) => Text(
                    _lines[i].text,
                    style: const TextStyle(
                      color: Color(0xFFFFFFFF),
                      fontFamily: 'monospace',
                      fontSize: 10,
                      decoration: TextDecoration.none,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
