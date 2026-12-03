// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Runs every scenario step table that the schema generator writes for the
// headless platform (tool/scenario/generated/*.headless.g.tsv) against the
// REAL app widgets, no display: one testWidgets per scenario file. A step finds
// its widget by the semantics id in the table (find.bySemanticsIdentifier), or
// by the generated ValueKey for that id when the step says by=key. The expected
// text of a step is the English string of its l10n-key (lib/l10n/intl_en.arb,
// the source of AppLocalizations en) or the literal value of the step.
//
// A step whose action this driver does not implement, a step with wired=no, a
// scenario without a fixture, and a step whose widget or text is missing all
// FAIL the test with the step id in the message; nothing is skipped silently.
// All values in the tables are fake; no stand login is used.
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/routes.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';
import 'support/finders.g.dart';

const _stepsDir = 'tool/scenario/generated';
const _enArb = 'lib/l10n/intl_en.arb';

/// One row of a step table (a "-" cell is null).
class Step {
  Step(this.cells);
  final Map<String, String?> cells;
  String get id => cells['step']!;
  String get action => cells['action']!;
  String? get sid => cells['semantics-id'];
  String? get assertKind => cells['assert'];
  String? get l10nKey => cells['l10n-key'];
  String? get within => cells['within-semantics-id'];
  String? get value => cells['value'];
  bool get byKey => cells['by'] == 'key';
  bool get wired => cells['wired'] == 'yes';
  @override
  String toString() => '$id ($action ${sid ?? ''})';
}

List<Step> loadSteps(String text) {
  final lines = const LineSplitter()
      .convert(text)
      .where((l) => l.isNotEmpty && !l.startsWith('#'))
      .toList();
  final head = lines.first.split('\t');
  return [
    for (final l in lines.skip(1))
      Step({
        for (final e in l.split('\t').asMap().entries)
          head[e.key]: e.value == '-' ? null : e.value,
      }),
  ];
}

/// English strings by l10n key, from the ARB file AppLocalizations en is built from.
Map<String, String> loadEnglish() {
  final arb = jsonDecode(File(_enArb).readAsStringSync()) as Map<String, dynamic>;
  return {
    for (final e in arb.entries)
      if (!e.key.startsWith('@') && e.value is String) e.key: e.value as String,
  };
}

/// What a scenario needs around the widgets: its first screen and how long a
/// tap is waited for. Registered by scenario id; an unknown id fails the test.
class Fixture {
  Fixture(this.pump, this.afterTap, {this.finish, this.verify, this.emit});
  final Future<void> Function(WidgetTester) pump;
  final Future<void> Function(WidgetTester) afterTap;

  /// Runs after the last step, pass or fail: stops what the fixture started
  /// (flutter_test checks for pending timers before any addTearDown runs).
  final void Function()? finish;

  /// Runs after the last step passed: checks what the stub backend saw (a bubble
  /// alone also shows for a send the backend refused).
  final void Function()? verify;

  /// Makes the scripted backend deliver one message from the other side with
  /// its next sync answer (the backend-emit step); null when the scenario's
  /// backend cannot, which fails such a step.
  final void Function(String body)? emit;
}

class _ChatBackend implements MatrixBackend {
  _ChatBackend({this.signedIn = false});

  /// A saved session: the backend reports a signed-in user and serves its room
  /// in every sync answer, as the app finds it after a restart.
  final bool signedIn;

  /// Bodies the other side sent; the next [syncPoll] hands them over once.
  final List<String> _incoming = [];
  int _incomingSeq = 0;

  void emit(String body) => _incoming.add(body);

  @override
  bool get isLoggedIn => signedIn;

  /// Bodies of the messages the app sent; they come back from [getMessages].
  final List<String> sent = [];

  @override
  Future<String?> sendMessage(String roomId, String contentJson) async {
    sent.add((jsonDecode(contentJson) as Map<String, dynamic>)['body'] as String);
    return '\$sent${sent.length}';
  }

  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<void> setTyping(String roomId, bool typing) async {}
  @override
  Future<BCSyncResult?> syncPoll() async {
    final bodies = List<String>.of(_incoming);
    _incoming.clear();
    if (!signedIn && bodies.isEmpty) return BCSyncResult('b', rooms: const []);
    return BCSyncResult(
      'b${++_incomingSeq}',
      rooms: [
        BCRoom(
          '!r:localhost',
          name: 'Room',
          membership: BCMembership.join,
          memberCount: 3,
          isEncrypted: true,
          latestEventTime: 1700000200000,
          newEvents: [
            for (final b in bodies)
              BCEvent(
                '\$in${++_incomingSeq}',
                senderId: '@zara:localhost',
                senderName: 'Zara',
                body: b,
                messageType: 'm.text',
                eventType: 'm.room.message',
                originServerTs: 1700000200000 + _incomingSeq,
                status: BCEventStatus.sent,
              ),
          ],
        ),
      ],
    );
  }
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult([
    for (var i = 0; i < sent.length; i++)
      BCEvent(
        '\$sent${i + 1}',
        senderId: '@me:localhost',
        body: sent[i],
        messageType: 'm.text',
        eventType: 'm.room.message',
        originServerTs: 1700000100000 + i * 1000,
        status: BCEventStatus.sent,
      ),
    for (var i = 0; i < 3; i++)
      BCEvent(
        '\$e$i',
        senderId: '@zara:localhost',
        senderName: 'Zara',
        body: 'body number $i',
        messageType: 'm.text',
        eventType: 'm.room.message',
        originServerTs: 1700000000000 + (3 - i) * 60000,
        status: BCEventStatus.sent,
      ),
  ], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Room', memberCount: 3, isEncrypted: true);
  @override
  Future<List<BCRoom>> getRooms() async => [
    BCRoom('!r:localhost', name: 'Room', memberCount: 3, isEncrypted: true),
  ];
  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;
  @override
  Future<List<String>> getIgnoredUsers() async => const [];
  @override
  Future<String?> getRoomImagePack(String roomId) async => null;
  @override
  Future<String?> getUserImagePack() async => null;
  @override
  Future<List<BCUser>> getMembers(String roomId) async => const [];
  @override
  String? getAccessTokenSync() => null;
  @override
  Future<String?> decryptMedia(String jobId, String fileJson) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void _bigView(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _pumpRouter(WidgetTester tester, GoRouter router) async {
  await tester.pumpWidget(
    MaterialApp.router(
      // the app theme floats every snackbar; the "sent" toast sets a margin
      theme: ThemeData(
        snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
      ),
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _settle(WidgetTester tester) => tester.pumpAndSettle();

Fixture _chatListToRoomFixture({List<String>? expectSent, bool canEmit = false}) {
  final backend = _ChatBackend();
  return Fixture((tester) async {
    _bigView(tester, const Size(800, 1600));
    BareChatBackend.injectTestBackend(backend);
    await BareChatBackend().startSync();
    await _pumpRouter(
      tester,
      GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => BCChatList(
              rooms: [
                BCRoom('!r:localhost', name: 'Room', membership: BCMembership.join),
              ],
              isLoggedIn: true,
            ),
          ),
          GoRoute(
            path: '/bc/rooms/:roomid',
            builder: (context, state) =>
                BCChatView(roomId: state.pathParameters['roomid']!),
          ),
        ],
      ),
    );
  }, (tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }, finish: () => BareChatBackend().stopSync(), verify: () {
    if (expectSent != null) expect(backend.sent, expectSent);
  }, emit: canEmit ? backend.emit : null);
}

// The app's own route table with a saved session: `/` redirects by the
// backend's login state, so a signed-in backend lands on the chat list.
Fixture _restartFixture() {
  final backend = _ChatBackend(signedIn: true);
  return Fixture((tester) async {
    _bigView(tester, const Size(800, 1600));
    BareChatBackend.injectTestBackend(backend);
    await BareChatBackend().startSync();
    await _pumpRouter(tester, GoRouter(routes: AppRoutes.routes));
  }, (tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }, finish: () => BareChatBackend().stopSync());
}

final Map<String, Fixture> fixtures = {
  // wrong password: the sign-in call is refused by the stub backend
  'login': Fixture((tester) async {
    _bigView(tester, const Size(400, 1400));
    final mock = MockMatrixBackend();
    when(() => mock.discoverHomeserver(any()))
        .thenAnswer((_) async => 'https://example.org');
    when(() => mock.login(any(), any(), any())).thenAnswer(
      (_) async => throw Exception('403 Forbidden: M_FORBIDDEN wrong password'),
    );
    BareChatBackend.injectTestBackend(mock);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCLogin(),
      ),
    );
    await tester.pumpAndSettle();
  }, (tester) async {
    // the sign-in button runs a spinner: bounded pumps, not pumpAndSettle
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  }),
  'logout': Fixture((tester) async {
    _bigView(tester, const Size(800, 1600));
    await BareChatBackend().init();
    await _pumpRouter(
      tester,
      GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => BCChatList(
              rooms: [
                BCRoom('!r:localhost', name: 'Room', membership: BCMembership.join),
              ],
              isLoggedIn: true,
            ),
          ),
          GoRoute(path: '/bc/login', builder: (context, state) => const BCLogin()),
        ],
      ),
    );
  }, _settle),
  // the chat list opens a room on the stub backend, which serves three messages
  'open-room': _chatListToRoomFixture(),
  // the same screens; a text typed into the composer and sent shows up as a bubble
  'send-message': _chatListToRoomFixture(expectSent: ['hello headless']),
  // the open room gets a message from the other side with the next sync answer
  'receive-message': _chatListToRoomFixture(canEmit: true),
  // a saved session: the real route table opens the chat list, not the login
  'restart': _restartFixture(),
};

Finder _find(Step s, String sid) {
  if (s.byKey) {
    final key = keysBySemanticsId[sid];
    if (key == null) throw TestFailure('step ${s.id}: no key for $sid');
    return find.byKey(key);
  }
  return find.bySemanticsIdentifier(sid);
}

String _text(Step s, Map<String, String> english) {
  final key = s.l10nKey;
  if (key != null) {
    final text = english[key];
    if (text == null) {
      throw TestFailure('step ${s.id}: l10n key $key has no plain English string');
    }
    return text;
  }
  final v = s.value;
  if (v == null) throw TestFailure('step ${s.id}: no l10n-key and no value');
  return v;
}

/// Runs one step; any failure is reported with the step id.
Future<void> runStep(
  WidgetTester tester,
  Step s,
  Map<String, String> english,
  Future<void> Function(WidgetTester) afterTap, {
  void Function(String body)? emit,
}) async {
  try {
    if (!s.wired) throw TestFailure('no widget carries the semantics id (wired=no)');
    final sid = s.sid;
    switch (s.action) {
      case 'enter-text':
        await tester.enterText(_find(s, sid!), s.value ?? '');
        await tester.pump();
      case 'tap':
        await tester.tap(_find(s, sid!));
        await afterTap(tester);
      case 'expect-present':
        expect(_find(s, sid!), findsOneWidget);
      case 'expect-absent':
        // with a text (value or l10n-key) the widget may exist but must not show it
        if (s.value == null && s.l10nKey == null) {
          expect(_find(s, sid!), findsNothing);
        } else {
          final text = find.text(_text(s, english));
          expect(
            sid == null ? text : find.descendant(of: _find(s, sid), matching: text),
            findsNothing,
          );
        }
      case 'backend-emit':
        final send = emit;
        if (send == null) {
          throw TestFailure('this scenario\'s backend cannot emit a message');
        }
        send(_text(s, english));
        await afterTap(tester);
      case 'expect-text':
        final text = find.text(_text(s, english));
        expect(
          sid == null ? text : find.descendant(of: _find(s, sid), matching: text),
          findsWidgets,
        );
      case 'check':
        final el = _find(s, sid!);
        expect(el, findsWidgets);
        switch (s.assertKind) {
          case 'text-not-equals':
            final texts = tester
                .widgetList<Text>(
                  find.descendant(of: el, matching: find.byType(Text)),
                )
                .map((t) => t.data ?? t.textSpan?.toPlainText())
                .toList();
            expect(texts, isNotEmpty);
            expect(texts, isNot(contains(_text(s, english))));
          case 'rect-inside':
            final outer = _find(s, s.within!);
            expect(outer, findsWidgets);
            final inner = tester.getRect(el.first);
            final box = tester.getRect(outer.first);
            expect(
              box.inflate(0.5).contains(inner.topLeft) &&
                  box.inflate(0.5).contains(inner.bottomRight),
              isTrue,
              reason: '$inner is not inside $box',
            );
          default:
            throw TestFailure('assert ${s.assertKind} is not implemented');
        }
      default:
        throw TestFailure('action ${s.action} is not implemented by this driver');
    }
  } on TestFailure catch (e) {
    throw TestFailure('step ${s.id}: ${e.message}');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final english = loadEnglish();

  setUpAll(() async {
    await initializeDateFormatting();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
  });

  tearDown(BareChatBackend.resetBackend);

  final files = Directory(_stepsDir)
      .listSync()
      .whereType<File>()
      .where((f) => f.path.endsWith('.headless.g.tsv'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));

  test('the generated headless step tables exist', () {
    expect(files, isNotEmpty);
  });

  for (final f in files) {
    final scenario = f.uri.pathSegments.last.split('.').first;
    testWidgets('schema scenario $scenario', (tester) async {
      final fixture = fixtures[scenario];
      if (fixture == null) {
        throw TestFailure('scenario $scenario has no fixture in this test');
      }
      final handle = tester.ensureSemantics();
      try {
        await fixture.pump(tester);
        for (final s in loadSteps(f.readAsStringSync())) {
          await runStep(tester, s, english, fixture.afterTap, emit: fixture.emit);
        }
        fixture.verify?.call();
      } finally {
        fixture.finish?.call();
        handle.dispose();
      }
    });
  }

  group('driver', () {
    Future<void> pumpDemo(WidgetTester tester) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              Semantics(identifier: LoginIds.error, child: const Text('boom')),
              SizedBox(
                width: 100,
                height: 40,
                child: Semantics(
                  identifier: LoginIds.signIn,
                  child: const Text('inner'),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    Step row(Map<String, String> c) => Step({
      'step': 's1',
      'wired': 'yes',
      for (final e in c.entries) e.key: e.value,
    });

    Future<void> noWait(WidgetTester t) async {}

    testWidgets('an unimplemented action fails with the step id', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpDemo(tester);
      await expectLater(
        runStep(tester, row({'action': 'relaunch-app'}), english, noWait),
        throwsA(
          isA<TestFailure>().having(
            (e) => e.message,
            'message',
            contains('step s1: action relaunch-app is not implemented'),
          ),
        ),
      );
      handle.dispose();
    });

    testWidgets('an unwired step fails with the step id', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpDemo(tester);
      await expectLater(
        runStep(
          tester,
          row({'action': 'expect-present', 'semantics-id': LoginIds.error, 'wired': 'no'}),
          english,
          noWait,
        ),
        throwsA(isA<TestFailure>()),
      );
      handle.dispose();
    });

    testWidgets('check text-not-equals and rect-inside pass and fail', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pumpDemo(tester);
      final notEq = {
        'action': 'check',
        'semantics-id': LoginIds.error,
        'assert': 'text-not-equals',
      };
      await runStep(tester, row({...notEq, 'value': 'other'}), english, noWait);
      await expectLater(
        runStep(tester, row({...notEq, 'value': 'boom'}), english, noWait),
        throwsA(isA<TestFailure>()),
      );
      final inside = {
        'action': 'check',
        'semantics-id': LoginIds.signIn,
        'assert': 'rect-inside',
      };
      await runStep(
        tester,
        row({...inside, 'within-semantics-id': LoginIds.signIn}),
        english,
        noWait,
      );
      await expectLater(
        runStep(
          tester,
          row({...inside, 'within-semantics-id': LoginIds.error}),
          english,
          noWait,
        ),
        throwsA(isA<TestFailure>()),
      );
      handle.dispose();
    });
  });
}
