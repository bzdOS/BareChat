// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Reminders the agent sets ring: the store keeps what was asked and never
// throws it away unread, the scheduler hands it to the system (or a timer where
// the system cannot schedule) and says which, and the tools tell the model
// the truth about it.
import 'dart:convert';

import 'package:barechat/barechat/app/device_records.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent_reminders_fakes.dart';
import 'support/memory_records.dart';

const _key = 'agent_reminders_v1';

Map<String, String> _aside() =>
    (DeviceRecords.instance as MemoryRecords).data[DeviceRecords.unreadableKind] ?? const {};

void main() {
  // A fixed "now" far from any test machine's clock.
  final now = DateTime.utc(2026, 12, 8, 6, 0, 0);
  DateTime clock() => now;
  setUp(() => SharedPreferences.setMockInitialValues({}));

  ReminderStore newStore() => ReminderStore(now: clock);

  group('store', () {
    test('add gives each reminder its own id in the reminder range and keeps it', () async {
      final s = newStore();
      final a = await s.add('milk', now.add(const Duration(hours: 1)));
      final b = await s.add('bread', now.add(const Duration(hours: 2)));
      expect(a.id, isNot(b.id));
      for (final r in [a, b]) {
        expect(r.id, greaterThanOrEqualTo(ReminderStore.idBase));
        expect(r.id, lessThan(ReminderStore.idBase + ReminderStore.idSpan));
      }
      expect((await newStore().load()).map((r) => r.title), ['milk', 'bread']);
    });

    test('parallel adds all land, each with its own id', () async {
      final s = newStore();
      final added = await Future.wait([
        for (var i = 0; i < 6; i++) s.add('r$i', now.add(Duration(hours: i + 1))),
      ]);
      expect({for (final r in added) r.id}.length, 6);
      expect((await s.load()).length, 6);
    });

    test('an entry stored before ids existed gets one, and keeps it next time', () async {
      SharedPreferences.setMockInitialValues({
        _key: jsonEncode([
          {'title': 'old', 'time': '2026-12-09T09:00:00.000Z'},
        ]),
      });
      final s = newStore();
      final first = (await s.load()).single;
      expect(first.title, 'old');
      expect(first.id, greaterThanOrEqualTo(ReminderStore.idBase));
      expect((await s.load()).single.id, first.id);
      final stored = (await DeviceRecords.instance.list('reminder')).values.single;
      expect((jsonDecode(stored) as Map)['id'], first.id);
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
    });

    test('a repeated id is made unique', () async {
      const id = ReminderStore.idBase + 5;
      SharedPreferences.setMockInitialValues({
        _key: jsonEncode([
          {'id': id, 'title': 'a', 'time': '2026-12-09T09:00:00.000Z'},
          {'id': id, 'title': 'b', 'time': '2026-12-09T10:00:00.000Z'},
        ]),
      });
      final ids = (await newStore().load()).map((r) => r.id).toSet();
      expect(ids.length, 2);
    });

    test('a value that cannot be read is kept aside, not lost, and the store goes on', () async {
      SharedPreferences.setMockInitialValues({_key: '{not json'});
      final s = newStore();
      expect(await s.load(), isEmpty);
      expect(_aside()[_key], '{not json');
      final r = await s.add('after', now.add(const Duration(hours: 1)));
      expect((await s.load()).single.id, r.id);
      expect(_aside()[_key], '{not json', reason: 'the damaged text stays');
    });

    test('one bad entry does not cost the good ones', () async {
      final raw = jsonEncode([
        {'title': 'good', 'time': '2026-12-09T09:00:00.000Z'},
        {'title': 'no time'},
        {'title': 'bad time', 'time': 'soon'},
      ]);
      SharedPreferences.setMockInitialValues({_key: raw});
      final s = newStore();
      expect((await s.load()).map((r) => r.title), ['good']);
      expect(_aside()[_key], raw);
    });

    test('add drops entries long past, keeps the recent past and the future', () async {
      final s = newStore();
      SharedPreferences.setMockInitialValues({
        _key: jsonEncode([
          {'id': ReminderStore.idBase, 'title': 'ancient', 'time': now.subtract(const Duration(days: 3)).toIso8601String()},
          {'id': ReminderStore.idBase + 1, 'title': 'today', 'time': now.subtract(const Duration(hours: 2)).toIso8601String()},
        ]),
      });
      await s.add('next', now.add(const Duration(hours: 1)));
      expect((await s.load()).map((r) => r.title), ['today', 'next']);
    });

    test('remove says whether it removed anything', () async {
      final s = newStore();
      final r = await s.add('x', now.add(const Duration(hours: 1)));
      expect(await s.remove(r.id), isTrue);
      expect(await s.remove(r.id), isFalse);
      expect(await s.load(), isEmpty);
    });

    test('upcoming is soonest first and leaves the past out', () async {
      final s = newStore();
      await s.add('later', now.add(const Duration(hours: 5)));
      await s.add('sooner', now.add(const Duration(hours: 1)));
      SharedPreferences.setMockInitialValues({
        _key: jsonEncode([
          for (final r in await s.load()) r.toJson(),
          {'id': ReminderStore.idBase + 99, 'title': 'past', 'time': now.subtract(const Duration(minutes: 5)).toIso8601String()},
        ]),
      });
      expect((await s.upcoming()).map((r) => r.title), ['sooner', 'later']);
    });
  });

  group('scheduler', () {
    Reminder r(int n, Duration after) => Reminder('r$n', now.add(after), id: ReminderStore.idBase + n);

    ReminderScheduler make(FakeReminderBackend b, {FakeTimers? t, Future<void> Function(int)? onFired}) =>
        ReminderScheduler(b, timer: (t ?? FakeTimers()).make, now: clock, onFired: onFired);

    test('where the system schedules, it is handed the reminder and no timer is armed', () async {
      final b = FakeReminderBackend();
      final s = make(b);
      final how = await s.schedule(r(1, const Duration(hours: 1)));
      expect(how, ReminderDelivery.os);
      expect(b.scheduled.single.title, 'r1');
      expect(b.scheduled.single.when, now.add(const Duration(hours: 1)));
      expect(s.armed, 0);
    });

    test('notifications switched off: nothing is scheduled and the reason is given', () async {
      final b = FakeReminderBackend()..allowed = false;
      final s = make(b);
      await expectLater(
        s.schedule(r(1, const Duration(hours: 1))),
        throwsA(isA<ReminderScheduleException>().having((e) => e.message, 'message', contains('switched off'))),
      );
      expect(b.scheduled, isEmpty);
      expect(s.armed, 0);
    });

    test('a refusal by the system is an exception, not a silent success', () async {
      final b = FakeReminderBackend()..failSchedule = true;
      await expectLater(make(b).schedule(r(1, const Duration(hours: 1))), throwsA(isA<ReminderScheduleException>()));
    });

    test('without system scheduling a timer rings it while the app runs, then the owner is told', () async {
      final b = FakeReminderBackend(os: false);
      final t = FakeTimers();
      final fired = <int>[];
      final s = make(b, t: t, onFired: (id) async => fired.add(id));
      final how = await s.schedule(r(1, const Duration(minutes: 90)));
      expect(how, ReminderDelivery.whileRunning);
      expect(b.scheduled, isEmpty);
      expect(t.made.single.wait, const Duration(minutes: 90));
      expect(s.armed, 1);
      t.made.single.fire();
      await Future<void>.delayed(Duration.zero);
      expect(b.shown.single.title, 'r1');
      expect(fired, [ReminderStore.idBase + 1]);
      expect(s.armed, 0);
    });

    test('a reminder already due rings at once on the timer path', () async {
      final b = FakeReminderBackend(os: false);
      final t = FakeTimers();
      await make(b, t: t).restore([r(1, const Duration(seconds: -5))]);
      expect(t.made.single.wait, Duration.zero);
    });

    test('cancel stops the timer; where the system holds it, the system is told', () async {
      final bt = FakeReminderBackend(os: false);
      final t = FakeTimers();
      final st = make(bt, t: t);
      await st.schedule(r(1, const Duration(hours: 1)));
      await st.cancel(ReminderStore.idBase + 1);
      expect(t.made.single.cancelled, isTrue);
      expect(st.armed, 0);

      final bo = FakeReminderBackend();
      await make(bo).cancel(ReminderStore.idBase + 2);
      expect(bo.cancelled, [ReminderStore.idBase + 2]);
    });

    test('cancel that the system refuses is not swallowed', () async {
      final b = FakeReminderBackend()..failCancel = true;
      await expectLater(make(b).cancel(ReminderStore.idBase + 1), throwsStateError);
    });

    test('restore on the system path re-plans what is missing, leaves what is held, drops stale ones of ours only', () async {
      final b = FakeReminderBackend()
        ..pending.addAll([
          ReminderStore.idBase + 1, // held
          ReminderStore.idBase + 9, // ours, no longer wanted
          42, // somebody else's notification
        ]);
      final s = make(b);
      await s.restore([r(1, const Duration(hours: 1)), r(2, const Duration(hours: 2))]);
      expect(b.scheduled.map((x) => x.id), [ReminderStore.idBase + 2]);
      expect(b.cancelled, [ReminderStore.idBase + 9]);
      expect(b.pending, containsAll([42, ReminderStore.idBase + 1, ReminderStore.idBase + 2]));
    });

    test('restore on the timer path arms every upcoming reminder', () async {
      final b = FakeReminderBackend(os: false);
      final t = FakeTimers();
      final s = make(b, t: t);
      await s.restore([r(1, const Duration(hours: 1)), r(2, const Duration(hours: 2))]);
      expect(s.armed, 2);
    });

    test('restore with nothing upcoming, or with notifications off, touches nothing', () async {
      final b = FakeReminderBackend();
      await make(b).restore(const []);
      expect(b.pendingCalls, 0);
      b.allowed = false;
      await make(b).restore([r(1, const Duration(hours: 1))]);
      expect(b.pendingCalls, 0);
      expect(b.scheduled, isEmpty);
    });

    test('restoreReminders never throws, even when the system fails', () async {
      final b = FakeReminderBackend()..failPending = true;
      final store = newStore();
      await store.add('x', now.add(const Duration(hours: 1)));
      await restoreReminders(store, make(b));
    });
  });

  group('tools', () {
    late ReminderStore store;
    late FakeReminderBackend backend;
    late FakeTimers timers;
    late ReminderScheduler scheduler;

    void build({bool os = true}) {
      store = newStore();
      backend = FakeReminderBackend(os: os);
      timers = FakeTimers();
      scheduler = ReminderScheduler(backend, timer: timers.make, now: clock);
    }

    CreateReminderTool create() => CreateReminderTool(store, scheduler, now: clock);
    setUp(build);

    test('current_time gives the local time with its offset, weekday and zone', () async {
      final out = await CurrentTimeTool(now: clock).run({});
      final m = RegExp(r'^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d\d:\d\d) \((\w+day), (.+)\)$').firstMatch(out);
      expect(m, isNotNull, reason: out);
      expect(DateTime.parse(m!.group(1)!).isAtSameMomentAs(now), isTrue, reason: 'the same instant as now');
      expect(m.group(2), 'Tuesday');
    });

    test('create_reminder on the system path stores it, schedules it, and says it rings with the app closed', () async {
      final out = await create().run({'title': 'milk', 'time': '2026-12-09T06:00:00Z'});
      expect(out, contains('even with the app closed'));
      expect(out, contains('"milk"'));
      expect((await store.load()).single.title, 'milk');
      expect(backend.scheduled.single.when, DateTime.utc(2026, 12, 9, 6));
    });

    test('create_reminder where the app must run says so', () async {
      build(os: false);
      final out = await create().run({'title': 'milk', 'time': '2026-12-09T06:00:00Z'});
      expect(out, contains('only while the app is running'));
      expect(timers.made, hasLength(1));
    });

    test('a time without an offset is the device\'s local time', () async {
      await create().run({'title': 'milk', 'time': '2026-12-09T09:00:00'});
      expect((await store.load()).single.time, DateTime(2026, 12, 9, 9).toUtc());
    });

    test('a time that is not in the future is refused with the current time, and nothing is kept', () async {
      await expectLater(
        create().run({'title': 'milk', 'time': '2026-12-08T05:59:00Z'}),
        throwsA(isA<ToolError>().having((e) => e.message, 'message', allOf(contains('not in the future'), contains('2026-12-08')))),
      );
      expect(await store.load(), isEmpty);
      expect(backend.scheduled, isEmpty);
    });

    test('notifications switched off: the model is told it was not set, and nothing is kept', () async {
      backend.allowed = false;
      await expectLater(
        create().run({'title': 'milk', 'time': '2026-12-09T06:00:00Z'}),
        throwsA(isA<ToolError>().having((e) => e.message, 'message', allOf(contains('was not set'), contains('switched off')))),
      );
      expect(await store.load(), isEmpty);
    });

    test('a refusal by the system leaves nothing stored either', () async {
      backend.failSchedule = true;
      await expectLater(create().run({'title': 'milk', 'time': '2026-12-09T06:00:00Z'}), throwsA(isA<ToolError>()));
      expect(await store.load(), isEmpty);
    });

    test('bad arguments', () async {
      for (final args in [
        {'title': '', 'time': '2026-12-09T06:00:00Z'},
        {'title': '   ', 'time': '2026-12-09T06:00:00Z'},
        {'title': 'x', 'time': 'tomorrow'},
        {'title': 'x'},
        {'title': 'x' * 501, 'time': '2026-12-09T06:00:00Z'},
      ]) {
        await expectLater(create().run(args), throwsA(isA<ToolError>()), reason: '$args');
      }
      expect(await store.load(), isEmpty);
    });

    test('at most 60 upcoming reminders: iOS holds 64 and the rest of the app needs a few', () async {
      for (var i = 0; i < CreateReminderTool.maxUpcoming; i++) {
        await create().run({'title': 'r$i', 'time': now.add(Duration(hours: i + 1)).toIso8601String()});
      }
      await expectLater(
        create().run({'title': 'one more', 'time': '2027-01-01T00:00:00Z'}),
        throwsA(isA<ToolError>().having((e) => e.message, 'message', contains('60'))),
      );
    });

    test('list_reminders: prose when there are none, otherwise id, title and local time soonest first', () async {
      final list = ListRemindersTool(store);
      expect(await list.run({}), 'No upcoming reminders.');
      final later = await store.add('later', now.add(const Duration(hours: 5)));
      final sooner = await store.add('sooner', now.add(const Duration(hours: 1)));
      final out = jsonDecode(await list.run({})) as List;
      expect(out.map((e) => (e as Map)['id']), [sooner.id, later.id]);
      expect((out.first as Map)['title'], 'sooner');
      expect(DateTime.parse((out.first as Map)['time'] as String).isAtSameMomentAs(sooner.time), isTrue);
    });

    test('cancel_reminder removes it from the store and from the clock', () async {
      final r = await store.add('x', now.add(const Duration(hours: 1)));
      await scheduler.schedule(r);
      final out = await CancelReminderTool(store, scheduler).run({'id': r.id});
      expect(out, contains('"x"'));
      expect(await store.load(), isEmpty);
      expect(backend.cancelled, [r.id]);
    });

    test('cancel_reminder with an unknown or non-integer id is an error', () async {
      final tool = CancelReminderTool(store, scheduler);
      await expectLater(tool.run({'id': 5}), throwsA(isA<ToolError>()));
      await expectLater(tool.run({'id': 'x'}), throwsA(isA<ToolError>()));
    });

    test('cancel_reminder that the system refuses keeps the reminder and says it is still set', () async {
      final r = await store.add('x', now.add(const Duration(hours: 1)));
      backend.failCancel = true;
      await expectLater(
        CancelReminderTool(store, scheduler).run({'id': r.id}),
        throwsA(isA<ToolError>().having((e) => e.message, 'message', contains('still set'))),
      );
      expect((await store.load()).single.id, r.id);
    });
  });
}
