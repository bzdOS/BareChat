// START_AI_HEADER
// MODULE: barechat/backend/room_write_queue.dart
// PURPOSE: Keeps the server writes of one room in the order they were asked
//   for, now that each core call runs on its own isolate and a later one could
//   overtake an earlier one (hang-up before invite, beacon stop before start,
//   "unarchive" before "archive").
// INTERFACE: RoomWriteQueue.run, RoomWriteQueue.laneOf.
// END_AI_HEADER

import 'package:flutter/foundation.dart';

// START_ROOM_WRITE_QUEUE
/// purpose: One FIFO lane per key; lanes never wait for each other.
/// intent: the single place where the order of room writes is decided.
class RoomWriteQueue {
  final _tails = <String, Future<void>>{};

  /// Test seam: awaited right before a queued write starts.
  @visibleForTesting
  Future<void> Function(String lane)? holdForTest;

  /// Test seam: no write is queued or running.
  @visibleForTesting
  bool get isIdle => _tails.isEmpty;

  /// The lane of a core call: its room id (the first argument), null for a
  /// call that is not about one room.
  static String? laneOf(List<Object?> args) {
    final first = args.isEmpty ? null : args.first;
    return first is String && first.startsWith('!') ? first : null;
  }

  /// purpose: Run [write] after every earlier write of [lane] has finished,
  ///   whether it succeeded or failed. A null lane runs at once.
  Future<T> run<T>(String? lane, Future<T> Function() write) {
    if (lane == null) return write();
    Future<T> start() async {
      final hold = holdForTest;
      if (hold != null) await hold(lane);
      return write();
    }

    final previous = _tails[lane];
    final result = previous == null ? start() : previous.then((_) => start());
    final tail = result.then<void>((_) {}, onError: (Object _) {});
    _tails[lane] = tail;
    tail.whenComplete(() {
      if (identical(_tails[lane], tail)) _tails.remove(lane);
    });
    return result;
  }
}
// END_ROOM_WRITE_QUEUE
