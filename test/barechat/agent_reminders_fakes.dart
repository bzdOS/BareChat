// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Fakes for the reminder tests: the device's notification side and its timers.
import 'dart:async';

import 'package:barechat/barechat/agent/domain/reminders.dart';

class FakeReminderBackend implements ReminderBackend {
  FakeReminderBackend({this.os = true});

  final bool os;
  bool allowed = true;
  bool failSchedule = false;
  bool failCancel = false;
  bool failPending = false;
  final scheduled = <({int id, String title, DateTime when})>[];
  final shown = <({int id, String title})>[];
  final cancelled = <int>[];
  final pending = <int>{};
  int pendingCalls = 0;

  @override
  bool get schedulesInOs => os;

  @override
  Future<bool> notificationsAllowed() async => allowed;

  @override
  Future<void> schedule(int id, String title, DateTime when) async {
    if (failSchedule) throw StateError('refused');
    scheduled.add((id: id, title: title, when: when));
    pending.add(id);
  }

  @override
  Future<void> show(int id, String title) async {
    shown.add((id: id, title: title));
  }

  @override
  Future<void> cancel(int id) async {
    if (failCancel) throw StateError('stuck');
    cancelled.add(id);
    pending.remove(id);
  }

  @override
  Future<Set<int>> pendingIds() async {
    pendingCalls++;
    if (failPending) throw StateError('no list');
    return {...pending};
  }
}

class FakeTimer implements Timer {
  FakeTimer(this.wait, this._callback);
  final Duration wait;
  final void Function() _callback;
  bool cancelled = false;
  bool fired = false;

  void fire() {
    if (cancelled || fired) return;
    fired = true;
    _callback();
  }

  @override
  void cancel() => cancelled = true;
  @override
  bool get isActive => !cancelled && !fired;
  @override
  int get tick => fired ? 1 : 0;
}

/// Timers a scheduler asked for, in order, to be fired by hand.
class FakeTimers {
  final made = <FakeTimer>[];
  Timer make(Duration wait, void Function() callback) {
    final t = FakeTimer(wait, callback);
    made.add(t);
    return t;
  }
}
