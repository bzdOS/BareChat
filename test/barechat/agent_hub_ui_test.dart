import 'dart:async';
import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/hub/hub_agent_tools.dart';
import 'package:barechat/barechat/agent/hub/hub_overview_page.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_view.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/utils.dart' show formatTimestamp;
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/widgets/hub/hub_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/fake_hub_core.dart';
import 'agent_fake_core.dart';

import 'support/finders.g.dart';

class _MemSecure extends FlutterSecureStorage {
  _MemSecure();
  final m = <String, String>{};
  @override
  Future<String?> read({required String key, dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async => m[key];
  @override
  Future<void> write({required String key, required String? value, dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async {
    m[key] = value!;
  }
  @override
  Future<void> delete({required String key, dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async {
    m.remove(key);
  }
}

Widget _app(Widget home) => MaterialApp(
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  home: home,
);

Future<AgentStore> _storeWithAssistant() async {
  final store = AgentStore(secure: _MemSecure());
  await store.saveConversation(AgentStore.newId(), AgentStore.newId(), [AgentMessage('user', 'hi'), AgentMessage('assistant', 'Do the thing')]);
  return store;
}

Future<void> _openChat(WidgetTester t, FakeHub hub) async {
  final store = await _storeWithAssistant();
  await t.pumpWidget(_app(AgentChatView(
    client: AgentClient(fakeCore(MockClient((_) async => http.Response('{}', 200)))),
    store: store,
    conversationId: (await store.loadConversations()).firstOrNull?.id,
    extraTools: HubAgentTools(core: hub.core()).load,
  )));
  await t.pumpAndSettle();
}

/// The words drawn inside what [f] found.
String _read(WidgetTester t, Finder f) => t
    .widgetList<Text>(find.descendant(of: f, matching: find.byType(Text), matchRoot: true))
    .map((w) => w.data ?? w.textSpan?.toPlainText())
    .join('\n');

Finder _id(String id) => find.bySemanticsIdentifier(id);

/// The strings of the language the screen with [f] is shown in.
L10n _l10n(WidgetTester t, Finder f) => L10n.of(t.element(f));

/// The core's words in the open details window.
String? _details(WidgetTester t) => t
    .widget<SelectableText>(find.descendant(of: HubOverviewFinders.errorDetailsText, matching: find.byType(SelectableText)))
    .data;
Finder _in(String id, String text) =>
    find.descendant(of: _id(id), matching: find.text(text));

/// The words of the one text drawn inside the element [id].
String? _words(WidgetTester t, String id) => t
    .widget<Text>(find.descendant(of: _id(id), matching: find.byType(Text)))
    .data;

Future<void> _openPage(WidgetTester t, FakeHub hub, {Size size = const Size(1000, 900)}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(_app(HubOverviewPage(core: hub.core())));
  await t.pumpAndSettle();
}

Future<void> _type(WidgetTester t, String id, String text) async {
  // a wide window keeps the new task field behind the open column's plus
  if (id == HubOverviewIds.newTask && _id(id).evaluate().isEmpty) {
    await t.tap(_id(HubOverviewIds.newTaskOpen));
    await t.pumpAndSettle();
  }
  await t.enterText(find.descendant(of: _id(id), matching: find.byType(TextField)), text);
}

/// A connection code of a local repository, and one of an ssh address whose
/// key is made up: the right shape, no real key.
const _code = '{"url":"/fleet/hub.git","node":"bc-test0001"}';
final _keyBody = base64.encode([...latin1.encode('openssh-key-v1'), 0, ...List.filled(120, 7)]);
final _hostKey = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI${'A' * 43}';
final _sshCode = jsonEncode({
  'url': 'ssh://hub@node.example:22/hub.git',
  'host_key': _hostKey,
  'node': 'bc-test0001',
  'key': '-----BEGIN OPENSSH PRIVATE KEY-----\n$_keyBody\n-----END OPENSSH PRIVATE KEY-----\n',
});

/// The code is asked behind the header's connection button.
Future<void> _invite(WidgetTester t, String text) async {
  await t.tap(_id(HubOverviewIds.link));
  await t.pumpAndSettle();
  await _type(t, HubOverviewIds.invite, text);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('the hub as a tab of the shell has no way back', (t) async {
    for (final asTab in [false, true]) {
      await t.pumpWidget(_app(const SizedBox.shrink()));
      await t.pumpAndSettle();
      // a page above another one, where the bar would offer to go back
      t
          .state<NavigatorState>(find.byType(Navigator))
          .push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  HubOverviewPage(core: FakeHub().core(), asTab: asTab),
            ),
          );
      await t.pumpAndSettle();
      expect(find.byType(BackButton), asTab ? findsNothing : findsOneWidget);
      await t.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('the task button adds the message to the hub inside the core', (t) async {
    final hub = FakeHub();
    await _openChat(t, hub);
    expect(hub.count('barechat_hub_open'), 0, reason: 'opened on first use only');
    await t.tap(find.byKey(const ValueKey('agent_hub_task')));
    await t.pumpAndSettle();
    expect(hub.tasks.single['title'], 'Do the thing');
    expect(hub.calls.first.$1, 'barechat_hub_open');
    expect(hub.calls.first.$2, ['/app-data/hub', kFakeHubKey]);
    expect(find.textContaining('t1'), findsOneWidget);
  });

  testWidgets('a task error is shown in the snackbar', (t) async {
    final hub = FakeHub()
      ..errors['barechat_hub_call'] = 'hub down'
      ..errorKinds['barechat_hub_call'] = 'local';
    await _openChat(t, hub);
    await t.tap(find.byKey(const ValueKey('agent_hub_task')));
    await t.pumpAndSettle();
    final notice = _id(AgentChatIds.agentHubTaskError);
    final l10n = _l10n(t, notice);
    expect(_read(t, notice), l10n.agentHubTaskFailed(l10n.hubFailLocal));
    await t.tap(_id(AgentChatIds.agentHubTaskDetails));
    await t.pumpAndSettle();
    expect(_details(t), 'hub down');
  });

  testWidgets('the hub button is there even when no tool loaded', (t) async {
    await t.pumpWidget(_app(AgentChatView(
      client: AgentClient(fakeCore(MockClient((_) async => http.Response('{}', 200)))),
      store: await _storeWithAssistant(),
      extraTools: () async => const <AgentTool>[],
    )));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('agent_hub_overview')), findsOneWidget);
  });

  test('the tools are the core actions; the writing ones ask first', () async {
    final hub = FakeHub();
    final tools = HubAgentTools(core: hub.core()).tools();
    expect(
      {for (final tool in tools) tool.name: tool.outward},
      {
        'hub_task_add': true,
        'hub_task_set': true,
        'hub_task_list': false,
        'hub_report': true,
        'hub_whatsnew': false,
        'hub_presence': false,
      },
    );
    final added = await findHubTool(tools, 'hub_task_add')!.run({'title': 'x'});
    expect(jsonDecode(added), {'id': 't1'});
    expect(hub.calls.last.$1, 'barechat_hub_call');
    expect(hub.calls.last.$2, ['task_add', '{"title":"x"}']);
  });

  for (final (language, partial) in const [('en', false), ('en', true)]) {
    testWidgets('a tapped card shows the whole task, narrow with large type '
        '($language, ${partial ? 'plugin without task_get' : 'full text'})', (
      t,
    ) async {
      final long = 'first line\n${'word ' * 400}the end';
      final cut = long.substring(0, 160);
      final hub = FakeHub()
        ..tasks.add({'id': 't1', 'title': cut, 'project': 'home', 'closed': false})
        ..fullTexts = partial ? null : {'t1': long};
      t.platformDispatcher.textScaleFactorTestValue = 2;
      t.platformDispatcher.localesTestValue = [Locale(language)];
      addTearDown(t.platformDispatcher.clearAllTestValues);
      await _openPage(t, hub, size: const Size(360, 800));
      await t.tap(find.byType(HubTaskCard));
      await t.pumpAndSettle();
      final shown = t
          .widget<SelectableText>(
            find.descendant(
              of: _id(HubOverviewIds.taskText),
              matching: find.byType(SelectableText),
            ),
          )
          .data;
      expect(shown, partial ? cut : long);
      expect(
        _id(HubOverviewIds.taskTextPartial),
        partial ? findsOneWidget : findsNothing,
      );
      expect(_read(t, _id(HubOverviewIds.taskMeta)), startsWith('t1'));
      expect(_id(HubOverviewIds.taskStatus), findsNWidgets(5));
      // the last of the five: closed
      final status = _id(HubOverviewIds.taskStatus).last;
      await t.ensureVisible(status);
      await t.tap(status);
      await t.pumpAndSettle();
      expect(_id(HubOverviewIds.columnOpen), findsNothing);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('a task tells what happened to it, in local time', (t) async {
    final hub = FakeHub();
    await _openPage(t, hub);
    await _type(t, HubOverviewIds.newTask, 'write the report');
    await t.tap(_id(HubOverviewIds.addTask));
    await t.pumpAndSettle();
    await t.tap(_in(HubOverviewIds.columnOpen, 'write the report'));
    await t.pumpAndSettle();
    String at(int hour) => formatTimestamp(
      DateTime.utc(2026, 1, 5, hour).millisecondsSinceEpoch,
      const Locale('en'),
    );
    expect(
      _words(t, HubOverviewIds.taskHistory),
      'History\n${at(12)} · Created · dev\n${at(13)} · Blocked',
    );
  });

  testWidgets('a hub in a repository on this disk has no key to seal', (t) async {
    final hub = FakeHub()
      ..state = {
        'state': 'synced',
        'joined': true,
        'key_storage': null,
        'transport': 'disk',
      };
    await _openPage(t, hub);
    expect(_words(t, HubOverviewIds.syncState), 'Connected');
  });

  for (final size in const [Size(390, 800), Size(1200, 800)]) {
    testWidgets('a task is added, is open, is closed, is closed (${size.width})', (t) async {
      final hub = FakeHub()..projects['other'] = 'Other';
      await _openPage(t, hub, size: size);
      expect(_id(HubOverviewIds.project), findsNWidgets(2));
      expect(_id(HubOverviewIds.syncState), findsNothing);

      await _type(t, HubOverviewIds.newTask, 'write the report');
      await t.tap(_id(HubOverviewIds.addTask));
      await t.pumpAndSettle();
      expect(_in(HubOverviewIds.columnOpen, 'write the report'), findsOneWidget);
      expect(_id(HubOverviewIds.columnClosed), findsNothing);

      await t.tap(_in(HubOverviewIds.columnOpen, 'write the report'));
      await t.pumpAndSettle();
      await t.tap(_in(HubOverviewIds.taskStatus, 'Closed'));
      await t.pumpAndSettle();
      expect(_id(HubOverviewIds.columnOpen), findsNothing);
      // a narrow row of filters scrolls: the last one may stand off screen
      await t.ensureVisible(_id(HubOverviewIds.closedToggle));
      await t.pumpAndSettle();
      await t.tap(_id(HubOverviewIds.closedToggle));
      await t.pumpAndSettle();
      expect(_in(HubOverviewIds.columnClosed, 'write the report'), findsOneWidget);
      expect(_id(HubOverviewIds.columnOpen), findsNothing);
      expect(hub.calls.where((c) => c.$1 == 'barechat_hub_call').last.$2, ['task_set', '{"id":"t1","status":"closed"}']);

      await t.tap(find.text('Other'));
      await t.pumpAndSettle();
      expect(find.text('write the report'), findsNothing);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('a widget of a plugin package from the hub is drawn after the sync brings it', (t) async {
    final hub = FakeHub()..state = {'state': 'synced', 'joined': true};
    await _openPage(t, hub);
    expect(_id(HubOverviewIds.metric), findsNothing, reason: 'the built-in view has no such widget');

    hub.packageWidgets = [
      {'type': 'MetricSpark', 'role': 'metric', 'data': {'values': [1, 3, 2], 'label': 'package'}},
    ];
    await t.pump(const Duration(seconds: 31));
    await t.pumpAndSettle();
    expect(_id(HubOverviewIds.metric), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a plugin that takes over after the page opened is drawn before the next exchange', (t) async {
    final hub = FakeHub()..state = {'state': 'synced', 'joined': true, 'plugin': {'from': 'app', 'version': '1'}};
    await _openPage(t, hub);
    expect(_id(HubOverviewIds.metric), findsNothing);
    final exchanges = hub.count('barechat_hub_sync');

    hub.packageWidgets = [
      {'type': 'MetricSpark', 'role': 'metric', 'data': {'values': [1, 3, 2], 'label': 'package'}},
    ];
    hub.state = {'state': 'synced', 'joined': true, 'plugin': {'from': 'hub', 'version': '2'}};
    await t.pump(const Duration(milliseconds: 600));
    await t.pumpAndSettle();
    expect(_id(HubOverviewIds.metric), findsOneWidget);
    expect(hub.count('barechat_hub_sync'), exchanges);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('one project needs no chooser on a phone, two get one', (t) async {
    await _openPage(t, FakeHub(), size: const Size(390, 800));
    expect(find.byType(ChoiceChip), findsNothing);
    await t.pumpWidget(const SizedBox());
    await _openPage(t, FakeHub()..projects['other'] = 'Other', size: const Size(390, 800));
    expect(find.byType(ChoiceChip), findsNWidgets(2));
  });

  testWidgets('an empty hub offers to connect by name, under its line', (t) async {
    await _openPage(t, FakeHub(), size: const Size(390, 800));
    final line = HubOverviewFinders.emptyHint;
    final connect = HubOverviewFinders.hintConnect;
    expect(_read(t, line), 'No tasks yet.');
    expect(_read(t, connect), 'Connect the fleet hub');
    expect(t.getTopLeft(connect).dy, greaterThanOrEqualTo(t.getBottomLeft(line).dy));
  });

  testWidgets('joining shows what has come, the files and then the sync state', (t) async {
    final hub = FakeHub()..joining = Completer<void>();
    await _openPage(t, hub);
    hub.state = {'state': 'joining', 'phase': 'download', 'received': 3 << 19};
    await _invite(t, _code);
    await t.tap(_id(HubOverviewIds.connect));
    // the closing dialog covers the page until its animation is over
    await t.pump(const Duration(milliseconds: 600));
    await t.pump(const Duration(milliseconds: 600));
    expect(_in(HubOverviewIds.syncState, 'Loading'), findsOneWidget);
    expect(_read(t, HubOverviewFinders.loadLine), 'Received 1.5 MB');
    hub.state = {'state': 'joining', 'phase': 'unpack', 'received': 3 << 19, 'done': 3, 'total': 12};
    await t.pump(const Duration(milliseconds: 600));
    await t.pump();
    expect(_read(t, HubOverviewFinders.loadLine), 'Writing files: 3 of 12');
    expect(t.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, 0.25);
    hub.state = {'state': 'synced', 'joined': true, 'at': 1};
    hub.joining!.complete();
    await t.pumpAndSettle();
    expect(hub.calls.firstWhere((c) => c.$1 == 'barechat_hub_join').$2, [_code]);
    expect(_in(HubOverviewIds.syncState, 'Connected'), findsOneWidget);
    expect(_id(HubOverviewIds.invite), findsNothing);
  });

  testWidgets('the hub opens after the first load, the exchange goes on behind it', (t) async {
    final hub = FakeHub()..joining = Completer<void>();
    await _openPage(t, hub);
    hub.state = {'state': 'joining', 'phase': 'unpack', 'received': 3 << 19};
    await _invite(t, _code);
    await t.tap(_id(HubOverviewIds.connect));
    await t.pump(const Duration(milliseconds: 600));
    await t.pump(const Duration(milliseconds: 600));
    expect(_read(t, HubOverviewFinders.loadLine), 'Unpacking 1.5 MB');
    // the core has the files and sends the join call on into its first exchange
    hub.state = {'state': 'syncing', 'joined': true, 'phase': 'download', 'received': 4096};
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(milliseconds: 600));
    }
    expect(hub.joining!.isCompleted, isFalse);
    expect(_id(HubOverviewIds.loadLine), findsNothing);
    expect(_id(HubOverviewIds.invite), findsNothing);
    expect(_in(HubOverviewIds.syncState, 'Loading'), findsNothing);
    hub.state = {'state': 'synced', 'joined': true, 'at': 1};
    hub.joining!.complete();
    await t.pumpAndSettle();
    expect(_in(HubOverviewIds.syncState, 'Connected'), findsOneWidget);
    expect(_id(HubOverviewIds.loadLine), findsNothing);
  });

  testWidgets('a failed join keeps the invitation out of the screen and the log', (t) async {
    final invite = _sshCode;
    final hub = FakeHub()..errors['barechat_hub_join'] = 'bad code $_keyBody in $invite';
    final log = <String>[];
    final print = debugPrint;
    debugPrint = (String? m, {int? wrapWidth}) => log.add('$m');
    try {
      await _openPage(t, hub);
      await _invite(t, invite);
      expect(t.widget<TextField>(find.descendant(of: _id(HubOverviewIds.invite), matching: find.byType(TextField))).obscureText, isTrue);
      await t.tap(_id(HubOverviewIds.connect));
      await t.pumpAndSettle();
    } finally {
      debugPrint = print;
    }
    // no kind from the core: its words, the invitation cut out
    expect(_read(t, HubOverviewFinders.errorLine), startsWith('Could not connect the fleet hub. bad code '));
    expect(_read(t, HubOverviewFinders.errorLine), isNot(contains(_keyBody.substring(0, 24))));
    await t.tap(_id(HubOverviewIds.errorDetails));
    await t.pumpAndSettle();
    expect(_details(t), isNot(contains(_keyBody.substring(0, 24))));
    await t.tap(_id(HubOverviewIds.errorDetailsClose));
    await t.pumpAndSettle();
    final shown = t.widgetList<Text>(find.byType(Text)).map((w) => '${w.data}').join('\n');
    expect('$shown\n${log.join('\n')}', isNot(contains(_keyBody.substring(0, 24))));
    expect((await hub.core().status()).joined, isFalse);

    // the repository never answered: a phrase by the core's kind, its words
    // behind the button, no promise to go on
    String? copied;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    for (final (kind, phrase) in <(String, String Function(L10n))>[
      ('offline', (l) => l.hubFailNoLink),
      ('silent', (l) => l.hubFailSilent),
      ('address', (l) => l.hubFailAddress),
      ('refused', (l) => l.hubFailRefused),
      ('server-key', (l) => l.hubFailServerKey),
      ('no-space', (l) => l.hubFailNoSpace),
      ('key-locked', (l) => l.hubFailKeyLocked),
      ('joined', (l) => l.hubFailJoined),
      ('record', (l) => l.hubFailRecord),
      ('busy', (l) => l.hubFailBusy),
      ('read-only', (l) => l.hubFailReadOnly),
      ('conflict', (l) => l.hubFailConflict),
      ('local', (l) => l.hubFailLocal),
      ('new to the app', (l) => 'core words of new to the app'),
    ]) {
      await t.pumpWidget(const SizedBox());
      final unreached = FakeHub()
        ..state = {
          'state': 'offline',
          'joined': false,
          'verdict': {'ok': false, 'kind': kind, 'reason': 'core words of $kind'},
        };
      await _openPage(t, unreached);
      final l10n = _l10n(t, HubOverviewFinders.errorLine);
      final line = _read(t, HubOverviewFinders.errorLine);
      expect(line, l10n.hubJoinFailed(phrase(l10n)));
      if (kind != 'new to the app') expect(line, isNot(contains('core words')));
      expect(HubOverviewFinders.loadLine, findsNothing);
      expect(HubOverviewFinders.loadRetry, findsNothing);
    }
    await t.tap(_id(HubOverviewIds.errorDetails));
    await t.pumpAndSettle();
    expect(_details(t), 'core words of new to the app');
    await t.tap(_id(HubOverviewIds.errorDetailsCopy));
    expect(copied, 'core words of new to the app');
  });

  testWidgets('a code wrapped by a messenger is put back together', (t) async {
    final hub = FakeHub();
    await _openPage(t, hub);
    final wrapped = StringBuffer('  \n');
    for (var i = 0; i < _sshCode.length; i += 37) {
      wrapped.write(_sshCode.substring(i, i + 37 < _sshCode.length ? i + 37 : _sshCode.length));
      wrapped.write('\r\n   ');
    }
    await _invite(t, '$wrapped');
    await t.tap(_id(HubOverviewIds.connect));
    await t.pumpAndSettle();
    final sent = jsonDecode(hub.calls.firstWhere((c) => c.$1 == 'barechat_hub_join').$2.single) as Map;
    expect(sent['url'], 'ssh://hub@node.example:22/hub.git');
    expect(sent['host_key'], _hostKey);
    expect((sent['key'] as String).replaceAll('\n', ''), '-----BEGIN OPENSSH PRIVATE KEY-----$_keyBody-----END OPENSSH PRIVATE KEY-----');
    // the field is empty once connected
    await t.tap(_id(HubOverviewIds.link));
    await t.pumpAndSettle();
    final field = find.descendant(of: _id(HubOverviewIds.invite), matching: find.byType(TextField));
    expect(t.widget<TextField>(field).controller!.text, isEmpty);
  });

  testWidgets('a broken code is said so and nothing is connected', (t) async {
    final hub = FakeHub();
    await _openPage(t, hub);
    for (final broken in [
      'invite-text',
      _sshCode.substring(0, _sshCode.length - 20),
      _sshCode.replaceFirst('bc-test0001', 'me'),
      _sshCode.replaceFirst('END OPENSSH', 'END'),
    ]) {
      if (find.byType(AlertDialog).evaluate().isEmpty) {
        await _invite(t, broken);
      } else {
        await _type(t, HubOverviewIds.invite, broken);
      }
      await t.tap(_id(HubOverviewIds.connect));
      await t.pumpAndSettle();
      expect(_read(t, HubOverviewFinders.codeError), startsWith('This is not a connection code'));
    }
    expect(hub.calls.where((c) => c.$1 == 'barechat_hub_join'), isEmpty);
  });

  testWidgets('every state of a joined hub has its word', (t) async {
    final hub = FakeHub()..state = {'state': 'synced', 'joined': true, 'at': 1};
    await _openPage(t, hub);
    expect(_in(HubOverviewIds.syncState, 'Connected'), findsOneWidget);

    hub.state = {
      'state': 'synced',
      'joined': true,
      'at': 2,
      'verdict': {'node': 'n', 'head': 'h', 'ok': false, 'reason': 'branch is closed'},
    };
    await t.pump(const Duration(seconds: 31));
    await t.pumpAndSettle();
    expect(_in(HubOverviewIds.syncState, 'Refused'), findsOneWidget);
    expect(_read(t, HubOverviewFinders.errorLine), _l10n(t, HubOverviewFinders.errorLine).hubFailRefused);

    hub.state = {
      'state': 'offline',
      'joined': true,
      'verdict': {'ok': false, 'kind': 'revoked'},
    };
    hub.errors['barechat_hub_sync'] = 'hub: sync: no';
    await t.pump(const Duration(seconds: 31));
    await t.pumpAndSettle();
    expect(_in(HubOverviewIds.syncState, 'Key revoked'), findsOneWidget);
    expect(_read(t, HubOverviewFinders.errorLine), contains(_l10n(t, HubOverviewFinders.errorLine).hubFailRevoked));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("the key is revoked when the core says so, not by an error's words", (t) async {
    final hub = FakeHub()
      ..state = {'state': 'offline', 'joined': true}
      ..errors['barechat_hub_sync'] = "hub: sync: ssh: the server does not accept this device's key";
    await _openPage(t, hub);
    expect(_in(HubOverviewIds.syncState, 'Offline'), findsOneWidget);

    hub.state = {
      'state': 'synced',
      'joined': true,
      'verdict': {'ok': false, 'kind': 'offline'},
    };
    await t.pump(const Duration(seconds: 31));
    await t.pumpAndSettle();
    expect(_in(HubOverviewIds.syncState, 'Offline'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a change of a joined hub that did not reach it is said so', (t) async {
    final hub = FakeHub()
      ..state = {'state': 'offline', 'joined': true, 'unsent': true}
      ..errors['barechat_hub_sync'] = 'no route';
    await _openPage(t, hub);
    await _type(t, HubOverviewIds.newTask, 'offline work');
    await t.tap(_id(HubOverviewIds.addTask));
    await t.pumpAndSettle();
    expect(_in(HubOverviewIds.syncState, 'Offline · changes not sent'), findsOneWidget);

    hub.errors.clear();
    hub.state = {'state': 'synced', 'joined': true, 'at': 2};
    await t.pump(const Duration(seconds: 31));
    await t.pumpAndSettle();
    expect(_in(HubOverviewIds.syncState, 'Connected'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a refusal of the fleet node is shown with its reason', (t) async {
    final hub = FakeHub()
      ..state = {
        'state': 'offline',
        'joined': true,
        'unsent': true,
        'verdict': {'node': 'n', 'head': 'h', 'ok': false, 'reason': 'over limit'},
      };
    await _openPage(t, hub);
    expect(_read(t, HubOverviewFinders.errorLine), _l10n(t, HubOverviewFinders.errorLine).hubFailRefused);
    await t.tap(_id(HubOverviewIds.errorDetails));
    await t.pumpAndSettle();
    expect(_details(t), 'over limit');
    expect(_id(HubOverviewIds.invite), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the open count of a project is beside it', (t) async {
    final hub = FakeHub()..open['home'] = 7;
    await _openPage(t, hub);
    expect(find.text('7'), findsOneWidget);
  });

  testWidgets('a hub that cannot open says why', (t) async {
    final hub = FakeHub()
      ..errors['barechat_hub_open'] = 'disk full'
      ..errorKinds['barechat_hub_open'] = 'no-space';
    await _openPage(t, hub);
    final l10n = _l10n(t, HubOverviewFinders.errorLine);
    final line = _read(t, HubOverviewFinders.errorLine);
    expect(line, l10n.agentHubLoadError(l10n.hubFailNoSpace));
    expect(line, isNot(contains('disk full')));
    await t.tap(_id(HubOverviewIds.errorDetails));
    await t.pumpAndSettle();
    expect(_details(t), 'disk full');
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('a slow link holds one sync, however many periods pass', (t) async {
    final hub = FakeHub()..state = {'state': 'synced', 'joined': true};
    final held = hub.holds['barechat_hub_sync'] = Completer<void>();
    final core = hub.core();
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: HubOverviewPage(core: core, syncEvery: const Duration(seconds: 1)),
      ),
    );
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(seconds: 1));
    }
    expect(hub.count('barechat_hub_sync'), 1);

    // A write meanwhile waits and is sent by one more round after this one.
    await core.call('task_add', {'title': 'x', 'project': 'home'});
    await t.pump();
    expect(hub.count('barechat_hub_sync'), 1);
    hub.holds.remove('barechat_hub_sync');
    held.complete();
    await t.pump();
    await t.pump();
    expect(hub.count('barechat_hub_sync'), 2);
    await t.pumpWidget(const SizedBox());
  });

}
