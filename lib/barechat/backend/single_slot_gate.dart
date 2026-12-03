// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Runs asynchronous operations one at a time, in the order they were asked.
///
/// The native core keeps the result of a `*_start` job in a slot named after
/// the operation (for message history the name is `messages`, with no room in
/// it). Starting a second job under the same name replaces the first one's
/// slot, and polling the name returns whichever result is there. Two history
/// reads for different rooms that overlap in time therefore swap results: the
/// open chat can be handed another room's timeline. Passing every start+poll
/// pair for such a shared name through one gate means only one of them is in
/// flight at any moment.
class SingleSlotGate {
  /// Completes when the last queued operation has finished, or null while the
  /// gate is idle. It is deliberately not a pre-completed future created with
  /// the gate: a future's callbacks are scheduled in the zone the future was
  /// created in, so an idle gate built in one zone (the app's root zone, a
  /// test's setup) would run the next caller's operation outside that
  /// caller's own zone, and a caller waiting on it under a fake clock would
  /// never see it start.
  Future<void>? _tail;

  /// Runs [op] after every earlier [run] call has finished (successfully or
  /// not) and returns its result or error. A failure never blocks the calls
  /// queued behind it. An idle gate starts [op] at once.
  Future<T> run<T>(Future<T> Function() op) {
    final previous = _tail;
    final Future<T> result = previous == null
        ? Future<T>.sync(op)
        : previous.then((_) => op());
    final Future<void> mine = result.then<void>((_) {}, onError: (Object _) {});
    _tail = mine;
    mine.then<void>((_) {
      if (identical(_tail, mine)) _tail = null;
    });
    return result;
  }
}
