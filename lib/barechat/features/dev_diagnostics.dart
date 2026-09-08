// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Debug-only introspection: structured logging ([bcDebug]) and on-demand
/// snapshots of the running app's live state ([DevCtl]).
///
/// ## Why this exists
///
/// Written 2026-08-25, directly out of two failures in an Android
/// device-verification pass:
///
/// 1. **A plain `print` hid the decisive detail.** Diagnosing a theme bug,
///    `print('rawThemeMode=$v')` produced `rawThemeMode=`. That was read as
///    "the key is missing" — but Dart renders a *null* as the text `null`,
///    so an empty trailer actually meant the empty string `""`. Null and
///    `""` are completely different diagnoses (key absent vs. key present
///    but blank), and the misreading sent the investigation down a dead end.
///    [bcDebug] emits one JSON object per line, so those two can never look
///    alike again.
///
/// 2. **Every question cost a full rebuild.** Answering "what does the app
///    actually think its theme is?" meant editing a `print`, rebuilding,
///    reinstalling, relaunching and grepping logcat — minutes per single bit
///    of information — while the only alternative signal was diffing
///    screenshots (a 0.20% pixel delta that turned out to be the status-bar
///    clock). [DevCtl] answers such questions on demand, without a rebuild,
///    by dumping structured state on request.
///
/// ## What it deliberately does *not* do
///
/// This surface is **read-only**. It reports state; it never changes it.
/// The previous approach — hand-editing `shared_prefs/*.xml` from outside
/// via `run-as sed -i` — mutated the very thing being measured and left
/// fingerprints on it (the rewritten file came back with mode 0666 while
/// every sibling was 0660). Keeping the debug channel observation-only means
/// a dump can never be the reason a reading looks strange.
///
/// ## Cost in release builds
///
/// None by default. Every entry point returns immediately unless
/// [kIntrospectionActive] (debug builds, or release builds compiled with
/// `--dart-define=BARECHAT_INSPECT=true`), so production releases pay no
/// cost and ship no debug surface at all.
///
/// ## Wire protocol (see also `scripts/devctl.py`)
///
/// Under the app's documents directory:
/// - `devctl.req` — touched by the host to request a dump.
/// - `devctl.state.json` — written by the app in response.
///
/// The host distinguishes a fresh response from a stale one by watching
/// `capturedAt` change, so no argument passing (and no shell quoting) is
/// involved in the request at all.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:barechat/config/build_info.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Log tag every structured debug line carries, so a host-side filter can be
/// an exact-match grep rather than a guess.
const String kDebugLogTag = 'BARECHAT_DBG';

/// Emit one structured debug line: `BARECHAT_DBG {"area":...,...}`.
///
/// No-op outside introspection-enabled builds (debug builds, or release builds
/// with `BARECHAT_INSPECT=true`). Values that JSON cannot encode are rendered
/// via `toString()` rather than throwing, so a diagnostic call can never be
/// the thing that breaks the code it is diagnosing.
void bcDebug(String area, Map<String, Object?> data) {
  if (!kIntrospectionActive) return;
  String payload;
  try {
    payload = jsonEncode(
      {'area': area, ...data},
      toEncodable: (o) => '$o',
    );
  } catch (e) {
    payload = jsonEncode({'area': area, 'encodeError': '$e'});
  }
  // ignore: avoid_print
  print('$kDebugLogTag $payload');
}

/// Supplies one named section of a [DevCtl] state snapshot.
///
/// Must be synchronous and side-effect free: it is called while producing a
/// dump, and a provider that blocked or mutated state would defeat the point.
typedef DevStateProvider = Map<String, Object?> Function();

/// Collects registered state providers and dumps them on request.
///
/// Register from wherever the state actually lives, e.g.:
///
/// ```dart
/// DevCtl.instance.register('theme', () => {'themeMode': themeMode.name});
/// ```
///
/// Registering the same area again replaces the previous provider, which is
/// what makes it safe to (re-)register from a `build` method with freshly
/// captured values.
class DevCtl {
  DevCtl._();

  static final DevCtl instance = DevCtl._();

  final Map<String, DevStateProvider> _providers = {};
  Timer? _timer;
  Directory? _dir;
  DateTime? _lastHandledRequest;

  /// Keys whose *values* are replaced by a placeholder in the `prefs`
  /// section. The key names themselves, and the value's type and length,
  /// still appear — enough to debug "is it set, is it blank" without the
  /// dump becoming somewhere secrets get written in the clear.
  static const List<String> _redactedKeyFragments = [
    'token',
    'secret',
    'password',
    'passphrase',
    'recovery',
    'credential',
  ];

  /// Register (or replace) the provider for [area]. No-op unless
  /// [kIntrospectionActive] is true (debug builds or release builds compiled
  /// with `BARECHAT_INSPECT=true`).
  void register(String area, DevStateProvider provider) {
    if (!kIntrospectionActive) return;
    _providers[area] = provider;
  }

  /// Begin watching for dump requests. No-op unless [kIntrospectionActive],
  /// when already started, or when there is no writable documents directory
  /// (unit tests, for instance) — in the last case the object simply stays
  /// inert.
  Future<void> start() async {
    if (!kIntrospectionActive || _timer != null) return;
    try {
      _dir = await getApplicationDocumentsDirectory();
    } catch (e) {
      bcDebug('devctl', {'event': 'inert', 'reason': '$e'});
      return;
    }
    _timer = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => unawaited(_poll()),
    );
    bcDebug('devctl', {
      'event': 'watching',
      'dir': _dir!.path,
      'requestFile': _requestFile.path,
      'stateFile': _stateFile.path,
    });
  }

  /// Stop watching. Mainly for tests; the app never needs to call it.
  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  File get _requestFile => File('${_dir!.path}/devctl.req');

  File get _stateFile => File('${_dir!.path}/devctl.state.json');

  Future<void> _poll() async {
    if (_dir == null) return;
    try {
      final request = _requestFile;
      if (!request.existsSync()) return;
      final stamp = request.lastModifiedSync();
      // Only respond to a request newer than the last one handled, so a
      // request file left lying around doesn't cause a dump every tick.
      if (_lastHandledRequest != null && !stamp.isAfter(_lastHandledRequest!)) {
        return;
      }
      _lastHandledRequest = stamp;
      await dump();
    } catch (e) {
      bcDebug('devctl', {'event': 'pollFailed', 'error': '$e'});
    }
  }

  /// Gather every registered section into one map.
  ///
  /// A provider that throws yields an `error` entry for its own section
  /// rather than aborting the whole snapshot — a broken provider should cost
  /// you that one section, not the dump you needed.
  Map<String, Object?> snapshot() {
    final out = <String, Object?>{
      'buildId': kBuildId,
      'capturedAt': DateTime.now().toIso8601String(),
      'debugMode': kDebugMode,
    };
    for (final entry in _providers.entries) {
      try {
        out[entry.key] = entry.value();
      } catch (e) {
        out[entry.key] = {'error': '$e'};
      }
    }
    return out;
  }

  /// Write the current [snapshot] to `devctl.state.json` and log a marker.
  ///
  /// The payload goes to a file rather than into the log line because a full
  /// snapshot readily exceeds logcat's per-message truncation limit; the log
  /// line just says a dump landed and how big it was.
  Future<void> dump() async {
    if (!kIntrospectionActive || _dir == null) return;
    try {
      final json = const JsonEncoder.withIndent('  ').convert(snapshot());
      await _stateFile.writeAsString(json, flush: true);
      bcDebug('devctl', {
        'event': 'dumped',
        'bytes': json.length,
        'sections': _providers.keys.toList(),
      });
    } catch (e) {
      bcDebug('devctl', {'event': 'dumpFailed', 'error': '$e'});
    }
  }

  /// Describe one value the way a diagnosis actually needs it: never
  /// collapsing `null` and `""` into the same rendering — the exact mistake
  /// this file exists to prevent.
  static Map<String, Object?> describe(Object? value, {String? keyName}) {
    if (value == null) {
      return {'value': null, 'isNull': true};
    }
    final redact = keyName != null &&
        _redactedKeyFragments
            .any((f) => keyName.toLowerCase().contains(f));
    if (value is String) {
      return {
        'value': redact ? '<redacted>' : value,
        'isNull': false,
        'type': 'String',
        'length': value.length,
        'isEmpty': value.isEmpty,
      };
    }
    return {
      'value': redact ? '<redacted>' : value,
      'isNull': false,
      'type': value.runtimeType.toString(),
    };
  }

  /// Same as [describe], applied across a whole key/value map — used for the
  /// `prefs` section.
  static Map<String, Object?> describeAll(Map<String, Object?> values) => {
        for (final e in values.entries) e.key: describe(e.value, keyName: e.key),
      };
}
