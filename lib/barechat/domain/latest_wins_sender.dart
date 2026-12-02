// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// purpose: One call in flight per key, and while it runs only the newest value
/// is kept: a burst of sends for the same key becomes the call already running
/// plus one more with the last value, never a queue and never two at once.
///
/// For a "read up to here" marker that is exactly the meaning: the receipt
/// that matters is the newest one, an older one sent after it would be ignored
/// by the server or move the marker back. It also bounds the cost of a server
/// that does not answer: a call that takes thirty seconds is one pending call
/// per room, not one per scroll event.
class LatestWinsSender<V> {
  /// A key is present while a call for it is running; its value is the newer
  /// value waiting behind that call, null when nothing is waiting.
  final Map<String, V?> _running = {};

  /// Whether a call for [key] is running right now.
  bool isRunning(String key) => _running.containsKey(key);

  /// Sends [value] for [key] through [call]. Returns when [value] — or a newer
  /// one that arrived meanwhile — has been sent; a send that finds a call
  /// running leaves its value for that call to pick up and returns at once.
  /// An error from [call] ends the chain for the key and is rethrown to the
  /// caller that started it; values waiting behind it are dropped, since the
  /// next send for the key starts a fresh chain.
  Future<void> send(String key, V value, Future<void> Function(V) call) async {
    if (_running.containsKey(key)) {
      _running[key] = value;
      return;
    }
    _running[key] = null;
    try {
      var next = value;
      while (true) {
        await call(next);
        final newer = _running[key];
        if (newer == null) return;
        _running[key] = null;
        next = newer;
      }
    } finally {
      _running.remove(key);
    }
  }
}
