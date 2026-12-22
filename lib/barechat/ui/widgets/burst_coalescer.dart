// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// MODULE: barechat/ui/widgets/burst_coalescer
// PURPOSE: One rule for screens that rebuild on backend notifications: a
//   burst applies once, not once per notification.
// END_AI_HEADER
import 'dart:async';

// START_BURST_COALESCER
/// purpose: Leading edge plus trailing debounce with a max wait: the first
/// [signal] after a quiet period applies at once; later ones only mark the
/// state dirty and restart a [window] timer, so a burst applies once when it
/// pauses, and a steady storm still applies every [maxWait]. The last state is
/// never dropped. The owner calls [cancel] from its dispose.
class BurstCoalescer {
  BurstCoalescer(
    this.apply, {
    this.window = const Duration(milliseconds: 250),
    this.maxWait = const Duration(seconds: 1),
  });

  final void Function() apply;
  final Duration window;
  final Duration maxWait;
  Timer? _debounce;
  Timer? _maxWait;
  bool _dirty = false;

  /// purpose: Report that the state [apply] shows has changed.
  /// input: none.
  /// output: none.
  /// sideEffects: may call [apply] now, else arms the timers.
  void signal() {
    if (_debounce == null && _maxWait == null) {
      apply();
      _debounce = Timer(window, _flush);
      return;
    }
    _dirty = true;
    _debounce?.cancel();
    _debounce = Timer(window, _flush);
    _maxWait ??= Timer(maxWait, _flush);
  }

  void cancel() {
    _debounce?.cancel();
    _maxWait?.cancel();
    _debounce = null;
    _maxWait = null;
  }

  void _flush() {
    cancel();
    if (!_dirty) return;
    _dirty = false;
    apply();
    // Opens a quiet window so the next signal does not apply at once.
    _debounce = Timer(window, _flush);
  }
}

// END_BURST_COALESCER
