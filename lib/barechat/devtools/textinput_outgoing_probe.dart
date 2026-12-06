// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Debug-only probe: names the outgoing `flutter/textinput` method that a tap
/// produces, and the Dart frames that issued it.
///
/// It exists because a tap on a text field in this app shows the IME and then
/// hides it again a couple of hundred milliseconds later, with nothing in
/// logcat saying which call did the hiding. The framework's own
/// `shouldProfilePlatformChannels` flag names the method but prints no stack,
/// so this wraps the binary messenger instead: one line per outgoing message
/// on that channel, plus the issuing frames.
///
/// Everything here is inert unless `kDebugMode` is true, and it is installed
/// by an explicit call from `main()`, never implicitly.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'input_trace.dart';
import 'semantics_trace.dart';

const String _probeChannel = 'flutter/textinput';
const String _marker = 'TEXTINPUT-PROBE-OUT';

/// Installs the probe. A no-op in a non-debug build unless the opt-in
/// `BARECHAT_INPUT_TRACE=1` switch is set (see `input_trace.dart`); under the
/// switch the redacted `INPUTTRACE` lines are emitted, in release too.
void installTextinputOutgoingProbe() {
  if (!kDebugMode && !InputTrace.enabled) {
    return;
  }
  // Constructing the subclass registers it as the binding instance, so the
  // `ensureInitialized()` call that follows in main() returns this one.
  _TextinputProbeBinding();
}

// Also carries the semantics trace (REQ-PLAT-065): this binding is created
// first whenever the probe is on (any debug run, or BARECHAT_INPUT_TRACE=1), and
// SemanticsTrace.installBindingIfEnabled() then finds a binding already made.
// The mixin passes the builder through untouched when the trace is off.
class _TextinputProbeBinding extends WidgetsFlutterBinding
    with SemanticsTraceMixin {
  BinaryMessenger? _probe;

  @override
  BinaryMessenger get defaultBinaryMessenger => _probe ??= _build();

  BinaryMessenger _build() {
    var m = super.defaultBinaryMessenger;
    if (kDebugMode) m = _ProbeMessenger(m);
    if (InputTrace.enabled) m = InputTraceMessenger(m);
    return m;
  }
}

class _ProbeMessenger implements BinaryMessenger {
  _ProbeMessenger(this.proxy);

  final BinaryMessenger proxy;

  int _seq = 0;

  @override
  Future<ByteData?>? send(String channel, ByteData? message) {
    if (channel == _probeChannel) {
      _record(message);
    }
    return proxy.send(channel, message);
  }

  @override
  Future<void> handlePlatformMessage(
    String channel,
    ByteData? data,
    PlatformMessageResponseCallback? callback,
  ) {
    // This class implements the messenger interface and must forward to the
    // wrapped messenger's same method; channelBuffers.push is not a
    // forwarding equivalent.
    // ignore: deprecated_member_use
    return proxy.handlePlatformMessage(channel, data, callback);
  }

  @override
  void setMessageHandler(String channel, MessageHandler? handler) {
    proxy.setMessageHandler(channel, handler);
  }

  void _record(ByteData? message) {
    String method;
    try {
      method = const JSONMethodCodec().decodeMethodCall(message).method;
    } catch (e) {
      method = '<decode failed: $e>';
    }
    final frames = StackTrace.current
        .toString()
        .split('\n')
        .where((l) => l.trim().isNotEmpty)
        .toList();
    // The frames that decide this question are the text-input and focus ones;
    // the first few are kept so the call site is visible even if the stack
    // comes back short.
    final named = frames
        .where(
          (l) =>
              l.contains('text_input') ||
              l.contains('editable_text') ||
              l.contains('focus_manager') ||
              l.contains('editable') ||
              l.contains('textfield'),
        )
        .take(6)
        .toList();
    final head = frames.take(4).toList();
    debugPrint('$_marker #${_seq++} $_probeChannel $method');
    for (final f in head) {
      debugPrint('$_marker   head $f');
    }
    for (final f in named) {
      debugPrint('$_marker   from $f');
    }
  }
}
