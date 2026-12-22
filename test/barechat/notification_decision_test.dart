// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The notification decision is the account's push-rule verdict for the event,
// evaluated by the core; the old local mute / mentions-only flags are moved to
// the server once and then never read.
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/notification_decision.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Backend implements MatrixBackend, EventNotifyActionsSource {
  /// Core verdict per event id; an id not in the map makes the core throw.
  final Map<String, EventNotifyActions> actions = {};
  final List<(String, String)> asked = [];

  @override
  Future<EventNotifyActions> eventNotifyActions(
    String roomId,
    String eventId,
  ) async {
    asked.add((roomId, eventId));
    final a = actions[eventId];
    if (a == null) throw Exception('core cannot tell');
    return a;
  }

  /// Server modes by room id; absent = the default (null).
  final Map<String, String> modes = {};
  final List<(String, String)> writes = [];
  bool failReads = false;
  bool failWrites = false;

  @override
  Future<String?> getRoomNotificationMode(String roomId) async {
    if (failReads) throw Exception('read failed');
    return modes[roomId];
  }

  @override
  Future<void> setRoomNotificationMode(String roomId, String mode) async {
    if (failWrites) throw Exception('write failed');
    writes.add((roomId, mode));
    modes[roomId] = mode;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PlainBackend implements MatrixBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('BCEvent.highlight', () {
    test('is read from the core event json', () {
      expect(
        BCEvent.fromJson({'id': 'e', 'highlight': true}).highlight,
        isTrue,
      );
      expect(
        BCEvent.fromJson({'id': 'e', 'highlight': false}).highlight,
        isFalse,
      );
      expect(BCEvent.fromJson({'id': 'e'}).highlight, isFalse);
    });
    test('survives withSenderName', () {
      final ev = BCEvent.fromJson({'id': 'e', 'highlight': true});
      expect(ev.withSenderName('Bob').highlight, isTrue);
    });
  });

  group('shouldNotifyRoomEvent follows the core push-rule verdict', () {
    const yes = EventNotifyActions(notify: true, highlight: false);
    const no = EventNotifyActions(notify: false, highlight: false);

    test(
      'the verdict for this event decides, whatever the DM / highlight hints say',
      () async {
        final b = _Backend()
          ..actions[r'$muted'] = no
          ..actions[r'$plain'] = yes;
        Future<bool> ask(String id, {bool dm = false, bool hl = false}) =>
            shouldNotifyRoomEvent(
              b,
              '!r:s',
              eventId: id,
              highlight: hl,
              isDirect: dm,
            );
        expect(await ask(r'$muted', dm: true, hl: true), isFalse);
        expect(await ask(r'$plain'), isTrue);
        expect(b.asked, [('!r:s', r'$muted'), ('!r:s', r'$plain')]);
      },
    );

    test('the verdict is asked from the backend it is given', () async {
      final a = _Backend()..actions[r'$e'] = no;
      final c = _Backend()..actions[r'$e'] = yes;
      expect(
        await shouldNotifyRoomEvent(
          a,
          '!r:s',
          eventId: r'$e',
          highlight: false,
          isDirect: false,
        ),
        isFalse,
      );
      expect(
        await shouldNotifyRoomEvent(
          c,
          '!r:s',
          eventId: r'$e',
          highlight: false,
          isDirect: false,
        ),
        isTrue,
      );
    });

    test(
      'when the core fails: DM and mention notify, a group message does not, and the reason is logged',
      () async {
        final b = _Backend(); // throws for every id
        final lines = <String>[];
        Future<bool> ask({required bool dm, required bool hl}) =>
            shouldNotifyRoomEvent(
              b,
              '!r:s',
              eventId: r'$x',
              highlight: hl,
              isDirect: dm,
              log: lines.add,
            );
        expect(await ask(dm: true, hl: false), isTrue);
        expect(await ask(dm: false, hl: true), isTrue);
        expect(await ask(dm: false, hl: false), isFalse);
        expect(lines, hasLength(3));
        expect(lines.every((l) => l.contains('core cannot tell')), isTrue);
      },
    );

    test('when the core fails a service message stays silent', () async {
      expect(
        await shouldNotifyRoomEvent(
          _Backend(),
          '!r:s',
          eventId: r'$x',
          highlight: true,
          isDirect: true,
          isNotice: true,
          log: (_) {},
        ),
        isFalse,
      );
    });

    test(
      'a backend that cannot evaluate, or an event without an id, takes the same fallback',
      () async {
        final lines = <String>[];
        final plain = _PlainBackend();
        expect(
          await shouldNotifyRoomEvent(
            plain,
            '!r:s',
            eventId: r'$x',
            highlight: false,
            isDirect: false,
            log: lines.add,
          ),
          isFalse,
        );
        final b = _Backend();
        expect(
          await shouldNotifyRoomEvent(
            b,
            '!r:s',
            eventId: null,
            highlight: false,
            isDirect: true,
            log: lines.add,
          ),
          isTrue,
        );
        expect(b.asked, isEmpty);
        expect(lines[0], contains('cannot evaluate'));
        expect(lines[1], contains('no id'));
      },
    );

    test(
      'EventNotifyActions.fromJson reads the core answer and rejects an error',
      () {
        final a = EventNotifyActions.fromJson({
          'notify': true,
          'highlight': true,
          'sound': 'default',
        })!;
        expect((a.notify, a.highlight, a.sound), (true, true, 'default'));
        expect(
          EventNotifyActions.fromJson({
            'notify': false,
            'highlight': false,
            'sound': null,
          })!.sound,
          isNull,
        );
        expect(EventNotifyActions.fromJson({'error': 'x'}), isNull);
        expect(EventNotifyActions.fromJson({'highlight': true}), isNull);
      },
    );
  });

  group('migrateLocalNotificationModes', () {
    Future<SharedPreferences> prefs(Map<String, Object> v) async {
      SharedPreferences.setMockInitialValues(v);
      return SharedPreferences.getInstance();
    }

    test(
      'writes the local mode when the server mode is the default, then drops the keys',
      () async {
        final p = await prefs({'muted_!a:s': true, 'mentions_only_!b:s': true});
        final b = _Backend();
        await migrateLocalNotificationModes(p, b);
        expect(b.modes, {'!a:s': 'mute', '!b:s': 'mentions'});
        expect(p.containsKey('muted_!a:s'), isFalse);
        expect(p.containsKey('mentions_only_!b:s'), isFalse);
      },
    );

    test('mute wins when both flags are set, and both keys go', () async {
      final p = await prefs({'muted_!a:s': true, 'mentions_only_!a:s': true});
      final b = _Backend();
      await migrateLocalNotificationModes(p, b);
      expect(b.modes['!a:s'], 'mute');
      expect(p.containsKey('muted_!a:s'), isFalse);
      expect(p.containsKey('mentions_only_!a:s'), isFalse);
    });

    test('a failed write keeps the key, the next start retries', () async {
      final p = await prefs({'muted_!a:s': true});
      final b = _Backend()..failWrites = true;
      await migrateLocalNotificationModes(p, b);
      expect(p.getBool('muted_!a:s'), isTrue);
      expect(b.modes, isEmpty);
      b.failWrites = false;
      await migrateLocalNotificationModes(p, b);
      expect(b.modes['!a:s'], 'mute');
      expect(p.containsKey('muted_!a:s'), isFalse);
    });

    test('a failed read keeps the key and writes nothing', () async {
      final p = await prefs({'muted_!a:s': true});
      final b = _Backend()..failReads = true;
      await migrateLocalNotificationModes(p, b);
      expect(p.getBool('muted_!a:s'), isTrue);
      expect(b.writes, isEmpty);
    });

    test('a server mode that is not the default is left alone', () async {
      final p = await prefs({'muted_!a:s': true});
      final b = _Backend()..modes['!a:s'] = 'all';
      await migrateLocalNotificationModes(p, b);
      expect(b.writes, isEmpty);
      expect(b.modes['!a:s'], 'all');
      // the stale local choice must not come back if the server rule is
      // later reset to the default
      expect(p.containsKey('muted_!a:s'), isFalse);
    });

    test('false flags and keys of other prefixes are not touched', () async {
      final p = await prefs({'muted_!a:s': false, 'muted_notaroom': true});
      final b = _Backend();
      await migrateLocalNotificationModes(p, b);
      expect(b.writes, isEmpty);
      expect(p.getBool('muted_!a:s'), isFalse);
      expect(p.getBool('muted_notaroom'), isTrue);
    });
  });
}
