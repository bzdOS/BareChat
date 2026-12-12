// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Reminders the agent sets for the user: what is stored, and who rings.
//
// A reminder is only worth the word if something rings at its time. The store
// keeps what was asked; a [ReminderScheduler] hands it to the system (iOS,
// macOS, Android: the system rings with the app closed) or, where the system
// cannot schedule (Linux, Windows), to a timer that rings only while the app
// runs. The tool says which of the two it got, so the model never promises a
// ring the device will not give.
import 'package:barechat/barechat/agent/domain/agent_log.dart';
import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class Reminder {
  /// The id of the notification that carries it; unique per reminder, inside
  /// [ReminderStore.idBase]..[ReminderStore.idBase] + [ReminderStore.idSpan].
  final int id;
  final String title;
  final DateTime time;
  const Reminder(this.title, this.time, {this.id = 0});

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'time': time.toUtc().toIso8601String(),
  };
}

/// App-local reminder storage (SharedPreferences).
///
/// An entry that cannot be read is dropped from the list but the stored text
/// is first copied to [unreadableName], so a damaged value never costs the
/// user the reminders that were fine, nor the damaged text itself.
class ReminderStore {
  ReminderStore({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  static const _name = 'agent_reminders_v1';

  /// Where the stored text is copied when part of it cannot be read.
  static const unreadableName = 'agent_reminders_v1.unreadable';

  /// Notification ids of reminders start here: far from the small ids and from
  /// the room hash ids the message notifications use.
  static const idBase = 0x5E000000;
  static const idSpan = 0x01000000;

  /// An entry stays in the store this long after its time (the list tool shows
  /// upcoming ones only), then goes.
  static const keepPast = Duration(days: 1);

  // Per store: the app has one ([AgentReminders.store]); see AgentStore.
  Future<void> _chain = Future.value();

  /// Runs [body] after every earlier call: a read-modify-write of the stored
  /// list must not interleave with another one.
  Future<T> _locked<T>(Future<T> Function() body) {
    final done = _chain.then((_) => body());
    _chain = done.then((_) {}, onError: (_) {});
    return done;
  }

  static bool _validId(int id) => id >= idBase && id < idBase + idSpan;

  Future<List<Reminder>> load() => _locked(_load);

  Future<List<Reminder>> _load() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_name);
    if (raw == null) return [];
    final items = <Reminder>[];
    var rewrite = false;
    var damaged = false;
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      damaged = true;
    }
    if (decoded is List) {
      for (final j in decoded) {
        try {
          final m = j as Map;
          items.add(
            Reminder(
              m['title'] as String,
              DateTime.parse(m['time'] as String),
              id: (m['id'] as num?)?.toInt() ?? 0,
            ),
          );
        } catch (_) {
          damaged = true;
        }
      }
    } else {
      damaged = true;
    }
    if (damaged) {
      AgentLog.warn(
        'ReminderStore',
        'part_of_the_stored_reminders_is_unreadable',
      );
      await p.setString(unreadableName, raw);
      rewrite = true;
    }
    // An entry stored before ids existed, or with a repeated one, gets its own.
    final seen = <int>{};
    var next = idBase;
    for (final r in items) {
      if (_validId(r.id) && r.id >= next) next = r.id + 1;
    }
    final out = <Reminder>[];
    for (final r in items) {
      if (_validId(r.id) && seen.add(r.id)) {
        out.add(r);
        continue;
      }
      rewrite = true;
      out.add(Reminder(r.title, r.time, id: _newId(next++, seen)));
    }
    if (rewrite) await _write(p, out);
    return out;
  }

  static int _newId(int candidate, Set<int> seen) {
    if (candidate >= idBase + idSpan) {
      throw StateError('no free reminder id');
    }
    seen.add(candidate);
    return candidate;
  }

  Future<void> _write(SharedPreferences p, List<Reminder> all) =>
      p.setString(_name, jsonEncode([for (final x in all) x.toJson()]));

  /// Stores a reminder and returns it with its id. Entries long past go.
  Future<Reminder> add(String title, DateTime time) => _locked(() async {
    final p = await SharedPreferences.getInstance();
    final cutoff = _now().subtract(keepPast);
    final all = [
      for (final r in await _load())
        if (r.time.isAfter(cutoff)) r,
    ];
    var next = idBase;
    for (final r in all) {
      if (r.id >= next) next = r.id + 1;
    }
    final added = Reminder(title, time.toUtc(), id: _newId(next, {}));
    await _write(p, [...all, added]);
    return added;
  });

  /// True when a reminder with [id] was stored and is gone now.
  Future<bool> remove(int id) => _locked(() async {
    final p = await SharedPreferences.getInstance();
    final all = await _load();
    final kept = [
      for (final r in all)
        if (r.id != id) r,
    ];
    if (kept.length == all.length) return false;
    await _write(p, kept);
    return true;
  });

  /// The reminders whose time has not come yet, soonest first.
  Future<List<Reminder>> upcoming() async {
    final now = _now();
    return [
      for (final r in await load())
        if (r.time.isAfter(now)) r,
    ]..sort((a, b) => a.time.compareTo(b.time));
  }
}

/// What the device can do about ringing; the part that talks to the system.
abstract class ReminderBackend {
  /// True when the system itself rings at the time, with the app closed.
  bool get schedulesInOs;

  /// False when the user has switched notifications off for the app.
  Future<bool> notificationsAllowed();

  /// Asks the system to ring at [when]. Only where [schedulesInOs].
  Future<void> schedule(int id, String title, DateTime when);

  /// Rings now.
  Future<void> show(int id, String title);

  Future<void> cancel(int id);

  /// The ids the system still holds. Only where [schedulesInOs].
  Future<Set<int>> pendingIds();
}

/// The reminder could not be put on the clock; [message] says why, for the
/// model and through it the user.
class ReminderScheduleException implements Exception {
  final String message;
  const ReminderScheduleException(this.message);
  @override
  String toString() => 'ReminderScheduleException($message)';
}

enum ReminderDelivery {
  /// The system rings at the time, app open or not.
  os,

  /// A timer rings at the time, only while the app runs.
  whileRunning,
}

typedef ReminderTimerFactory = Timer Function(Duration, void Function());

class ReminderScheduler {
  ReminderScheduler(
    this.backend, {
    this.onFired,
    ReminderTimerFactory? timer,
    DateTime Function()? now,
  }) : _timer = timer ?? Timer.new,
       _now = now ?? DateTime.now;

  final ReminderBackend backend;

  /// Called after a timer rang, so the owner can drop the reminder: nothing
  /// else tells the store that a reminder of the timer path has been shown.
  final Future<void> Function(int id)? onFired;

  final ReminderTimerFactory _timer;
  final DateTime Function() _now;
  final Map<int, Timer> _timers = {};

  Future<ReminderDelivery> schedule(Reminder r) async {
    if (!await backend.notificationsAllowed()) {
      throw const ReminderScheduleException(
        'notifications are switched off for this app, so nothing would ring; '
        'the user has to allow them in the system settings',
      );
    }
    if (backend.schedulesInOs) {
      try {
        await backend.schedule(r.id, r.title, r.time);
      } catch (e) {
        AgentLog.error(
          'ReminderScheduler',
          'the_system_refused',
          cause: e,
          fields: {'detail': '$e'},
        );
        throw const ReminderScheduleException(
          'the system refused to schedule the notification',
        );
      }
      return ReminderDelivery.os;
    }
    _arm(r);
    return ReminderDelivery.whileRunning;
  }

  void _arm(Reminder r) {
    _timers.remove(r.id)?.cancel();
    final wait = r.time.difference(_now());
    _timers[r.id] = _timer(wait.isNegative ? Duration.zero : wait, () {
      _timers.remove(r.id);
      unawaited(_ring(r));
    });
  }

  Future<void> _ring(Reminder r) async {
    try {
      await backend.show(r.id, r.title);
    } catch (e) {
      AgentLog.error(
        'ReminderScheduler',
        'could_not_show_a_reminder',
        cause: e,
        fields: {'detail': '$e'},
      );
    }
    try {
      await onFired?.call(r.id);
    } catch (e) {
      AgentLog.error(
        'ReminderScheduler',
        'could_not_drop_a_rung_reminder',
        cause: e,
        fields: {'detail': '$e'},
      );
    }
  }

  /// Takes the reminder off the clock. Throws when the system keeps it, so the
  /// caller does not forget a reminder that would still ring.
  Future<void> cancel(int id) async {
    _timers.remove(id)?.cancel();
    if (backend.schedulesInOs) await backend.cancel(id);
  }

  /// Puts [upcoming] on the clock again after a start: the timers of the
  /// timer path are gone with the process; the system's own list may have
  /// lost entries (an update, a restore) or still hold cancelled ones.
  Future<void> restore(List<Reminder> upcoming) async {
    if (upcoming.isEmpty) return;
    if (!await backend.notificationsAllowed()) return;
    if (!backend.schedulesInOs) {
      for (final r in upcoming) {
        _arm(r);
      }
      return;
    }
    final held = await backend.pendingIds();
    final wanted = {for (final r in upcoming) r.id};
    for (final id in held) {
      if (ReminderStore._validId(id) && !wanted.contains(id)) {
        await backend.cancel(id);
      }
    }
    for (final r in upcoming) {
      if (held.contains(r.id)) continue;
      try {
        await backend.schedule(r.id, r.title, r.time);
      } catch (e) {
        AgentLog.error(
          'ReminderScheduler',
          'could_not_restore_a_reminder',
          cause: e,
          fields: {'detail': '$e'},
        );
      }
    }
  }

  /// Timers armed right now (the timer path).
  int get armed => _timers.length;
}

/// Puts the stored upcoming reminders back on the clock. Never throws: it runs
/// at start-up, where a failure has nobody to tell.
Future<void> restoreReminders(
  ReminderStore store,
  ReminderScheduler scheduler,
) async {
  try {
    await scheduler.restore(await store.upcoming());
  } catch (e) {
    AgentLog.error(
      'reminders',
      'restore_failed',
      cause: e,
      fields: {'detail': '$e'},
    );
  }
}
