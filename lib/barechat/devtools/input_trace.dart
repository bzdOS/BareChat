// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Opt-in input trace, enabled ONLY by the environment variable
/// `BARECHAT_INPUT_TRACE=1` (desktop). It exists to show, in a RELEASE build's
/// log, where a typed line that vanishes dies between the embedder and Dart.
///
/// One line per event, `INPUTTRACE <ms> <what>`, where `<ms>` is a monotonic
/// millisecond clock anchored to the wall clock at first use:
///   - a hardware key event reaching Dart: down / up / repeat and a counter;
///   - an outgoing `flutter/textinput` call: method name, the client id for
///     `setClient`, text LENGTH and selection offsets for `setEditingState`;
///   - an incoming `TextInputClient.*` call: method name and text length;
///   - a primary focus change (see `FocusTrace`);
///   - REQ-PLAT-064: the text-input connection lifecycle, `out TextInput.setClient`
///     / `clearClient` with `client=<id> trigger=<focus|rebuild|connection-error|unknown>`;
///   - REQ-PLAT-064: one `composer len=<n> sel=<b>..<e> focus=<bool>` line per
///     composer build, only when one of the values changed.
///
/// Redaction is the contract: no line ever carries a typed character, a key
/// label or any text. Lengths and offsets only.
library;

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const String _textInputChannel = 'flutter/textinput';

class InputTrace {
  InputTrace._();

  /// Test-only override of the environment lookup.
  @visibleForTesting
  static bool? enabledOverride;

  /// Test-only sink, so a test reads the lines without replacing `debugPrint`.
  @visibleForTesting
  static void Function(String line)? testSink;

  static bool get enabled {
    final o = enabledOverride;
    if (o != null) return o;
    if (kIsWeb) return false;
    try {
      return Platform.environment['BARECHAT_INPUT_TRACE'] == '1';
    } catch (_) {
      return false;
    }
  }

  static final Stopwatch _clock = Stopwatch()..start();
  static final int _baseMs = DateTime.now().millisecondsSinceEpoch;
  static int _keySeq = 0;
  static bool _keysInstalled = false;

  static String? _cause;
  static int _causeAtMs = -1;
  static String _lastClient = '?';
  static int? _lenSeen;
  static int? _baseSeen;
  static int? _extentSeen;
  static bool? _focusSeen;

  // START_INPUT_TRACE_CAUSE
  /// purpose: Record the latest known cause of a text-input connection change.
  /// input: cause: String - one of focus, rebuild, connection-error.
  /// output: void.
  /// sideEffects: stores the cause and its time; a rebuild never replaces a
  /// focus or connection-error cause recorded in the last 50 ms.
  static void noteCause(String cause) {
    if (!enabled) return;
    final now = _clock.elapsedMilliseconds;
    if (cause == 'rebuild' &&
        _cause != null &&
        _cause != 'rebuild' &&
        now - _causeAtMs <= 50) {
      return;
    }
    _cause = cause;
    _causeAtMs = now;
  }

  /// purpose: The cause recorded in the last 50 ms, else `unknown`.
  /// input: none.
  /// output: String - the trigger name.
  /// sideEffects: none.
  @visibleForTesting
  static String currentTrigger() {
    final c = _cause;
    if (c != null && _clock.elapsedMilliseconds - _causeAtMs <= 50) return c;
    return 'unknown';
  }
  // END_INPUT_TRACE_CAUSE

  // START_INPUT_TRACE_COMPOSER
  /// purpose: REQ-PLAT-064: one redacted line about the composer controller.
  /// input: value: TextEditingValue - only its length and selection offsets
  /// are read; hasFocus: bool - whether the composer focus node has focus.
  /// output: void.
  /// sideEffects: emits one `composer len= sel= focus=` line when any of the
  /// four values differs from the last emitted ones; never emits text.
  static void traceComposer(TextEditingValue value, bool hasFocus) {
    if (!enabled) return;
    final len = value.text.length;
    final base = value.selection.baseOffset;
    final extent = value.selection.extentOffset;
    if (len == _lenSeen &&
        base == _baseSeen &&
        extent == _extentSeen &&
        hasFocus == _focusSeen) {
      return;
    }
    _lenSeen = len;
    _baseSeen = base;
    _extentSeen = extent;
    _focusSeen = hasFocus;
    emit('composer len=$len sel=$base..$extent focus=$hasFocus');
  }
  // END_INPUT_TRACE_COMPOSER

  static int nowMs() => _baseMs + _clock.elapsedMilliseconds;

  /// Emits one line. A no-op when the switch is off.
  static void emit(String what) {
    if (!enabled) return;
    final line = 'INPUTTRACE ${nowMs()} $what';
    testSink?.call(line);
    debugPrint(line);
  }

  /// Registers the hardware key handler. Needs an initialised binding.
  /// Returns whether it was installed; false (and nothing registered) when the
  /// switch is off.
  static bool installHardwareKeys() {
    if (!enabled || _keysInstalled) return false;
    _keysInstalled = true;
    HardwareKeyboard.instance.addHandler(_onKey);
    return true;
  }

  @visibleForTesting
  static void resetForTest() {
    if (_keysInstalled) HardwareKeyboard.instance.removeHandler(_onKey);
    _keysInstalled = false;
    _keySeq = 0;
    _cause = null;
    _causeAtMs = -1;
    _lastClient = '?';
    _lenSeen = _baseSeen = _extentSeen = null;
    _focusSeen = null;
    enabledOverride = null;
    testSink = null;
  }

  static bool _onKey(KeyEvent event) {
    final type = switch (event) {
      KeyDownEvent() => 'down',
      KeyUpEvent() => 'up',
      KeyRepeatEvent() => 'repeat',
      _ => 'other',
    };
    emit('key #${_keySeq++} $type');
    return false; // observe only; never consume.
  }

  /// Redacted description of an outgoing `flutter/textinput` message.
  static String describeOutgoing(ByteData? message) {
    try {
      final call = const JSONMethodCodec().decodeMethodCall(message);
      final a = call.arguments;
      switch (call.method) {
        case 'TextInput.setClient':
          _lastClient = '${a is List && a.isNotEmpty ? a[0] : '?'}';
          return 'out ${call.method} client=$_lastClient '
              'trigger=${currentTrigger()}';
        case 'TextInput.clearClient':
          return 'out ${call.method} client=$_lastClient '
              'trigger=${currentTrigger()}';
        case 'TextInput.setEditingState':
          if (a is Map) {
            final t = a['text'];
            return 'out ${call.method} len=${t is String ? t.length : '?'} '
                'sel=${a['selectionBase']}..${a['selectionExtent']}';
          }
      }
      return 'out ${call.method}';
    } catch (_) {
      return 'out <undecodable>';
    }
  }

  /// Redacted description of an incoming `TextInputClient.*` call.
  static String describeIncoming(ByteData? message) {
    try {
      final call = const JSONMethodCodec().decodeMethodCall(message);
      final a = call.arguments;
      var extra = '';
      if (call.method == 'TextInputClient.onConnectionClosed') {
        noteCause('connection-error');
      }
      if (a is List && a.isNotEmpty) {
        extra = ' client=${a[0]}';
        for (final e in a.skip(1)) {
          if (e is Map) {
            final t = e['text'];
            if (t is String) extra += ' len=${t.length}';
            final d = e['deltas'];
            if (d is List) extra += ' deltas=${d.length}';
          }
        }
      }
      return 'in ${call.method}$extra';
    } catch (_) {
      return 'in <undecodable>';
    }
  }
}

/// Forwarding messenger that traces `flutter/textinput` in both directions and
/// otherwise delegates untouched; the incoming handler is wrapped, not
/// replaced, so the framework still receives every call.
class InputTraceMessenger implements BinaryMessenger {
  InputTraceMessenger(this.proxy);

  final BinaryMessenger proxy;

  @override
  Future<ByteData?>? send(String channel, ByteData? message) {
    if (channel == _textInputChannel) {
      InputTrace.emit(InputTrace.describeOutgoing(message));
    }
    return proxy.send(channel, message);
  }

  @override
  Future<void> handlePlatformMessage(
    String channel,
    ByteData? data,
    PlatformMessageResponseCallback? callback,
  ) {
    // Must forward to the wrapped messenger's same method.
    // ignore: deprecated_member_use
    return proxy.handlePlatformMessage(channel, data, callback);
  }

  @override
  void setMessageHandler(String channel, MessageHandler? handler) {
    if (channel == _textInputChannel && handler != null) {
      proxy.setMessageHandler(channel, (ByteData? message) {
        InputTrace.emit(InputTrace.describeIncoming(message));
        return handler(message);
      });
      return;
    }
    proxy.setMessageHandler(channel, handler);
  }
}
