// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Focus trace — who moved focus, and when.
//
// Why this exists. The Android symptom being chased is a field that takes
// focus, raises the IME, and then has the input connection torn down a
// couple of hundred milliseconds later. Nothing in a release logcat names the
// channel method that did it, so the question "what stole focus" had to be
// answered from inside the app instead.
//
// The listener has to live HERE, in Dart, and not in the Activity: Flutter's
// [FocusManager] is a Dart object. A Kotlin `View.OnFocusChangeListener` on
// the FlutterView cannot answer this question at all, because focus inside a
// Flutter app never moves between Android views — the FlutterView stays the
// focused view and the engine routes focus to the field internally. That is
// also why an accessibility dump can report one field as focused while the
// window still serves the FlutterView.
//
// What it prints, per focus change, one line each:
//
//   focusTrace t=<ms since install> node=<label> focus=<true|false>
//              primary=<true|false>
//
// A tap into an unfocused field therefore prints TWO lines: the node that lost
// focus with focus=false, then the tapped node with focus=true. A tap into the
// field that already has focus prints ONE line. No line at all means no focus
// change happened, which is itself the answer.
//
// Nodes are named by [FocusNode.debugLabel]. A node without one prints as
// `unlabelled`, and that is the honest reading — not a bug in the tracer.
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

class FocusTrace {
  FocusTrace._();

  static bool _installed = false;
  static Stopwatch? _clock;

  /// Installs the listener. A no-op outside debug builds: a diagnostic that
  /// ships enabled in a release build is a release build that has to keep the
  /// diagnostic forever, so this is pinned rather than left to a setting.
  static void install() {
    if (_installed || !kDebugMode) return;
    _installed = true;
    _clock = Stopwatch()..start();
    FocusManager.instance.addListener(_onFocusChange);
  }

  /// Test-only sink. Present so a test can read the lines WITHOUT replacing
  /// `debugPrint`: that is a foundation variable, and flutter_test fails the
  /// test body for changing one and not putting it back.
  @visibleForTesting
  static void Function(String message)? testSink;

  static void _onFocusChange() {
    final clock = _clock;
    if (clock == null) return;
    final node = FocusManager.instance.primaryFocus;
    // The node that just CHANGED is not necessarily the primary one — when
    // focus leaves A for B, the notification fires while the manager already
    // reports B. Printing the node that changed is the whole point, so the
    // manager's own view is only used for the primary flag.
    final line = 'focusTrace t=${clock.elapsedMilliseconds}ms '
        'node=${_label(node)} '
        'focus=${node?.hasFocus} '
        'primary=${node?.hasPrimaryFocus}';
    debugPrint(line);
    testSink?.call(line);
  }

  static String _label(FocusNode? node) {
    if (node == null) return 'none';
    final label = node.debugLabel;
    if (label != null && label.isNotEmpty) return label;
    return 'unlabelled';
  }

  /// Test-only: forget that the listener was installed, so a test can install
  /// it again against a fresh manager.
  @visibleForTesting
  static void resetForTest() {
    if (_installed) {
      FocusManager.instance.removeListener(_onFocusChange);
    }
    _installed = false;
    _clock = null;
    testSink = null;
  }
}
