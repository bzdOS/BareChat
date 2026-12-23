import 'dart:async';
import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/hub/hub_agent_tools.dart';
import 'package:barechat/barechat/agent/hub/hub_overview_page.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_view.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/fake_hub_core.dart';
import 'agent_fake_core.dart';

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

Finder _id(String id) => find.bySemanticsIdentifier(id);
Finder _in(String id, String text) =>
    find.descendant(of: _id(id), matching: find.text(text));

Future<void> _openPage(WidgetTester t, FakeHub hub, {Size size = const Size(1000, 900)}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(_app(HubOverviewPage(core: hub.core())));
  await t.pumpAndSettle();
}

Future<void> _type(WidgetTester t, String id, String text) =>
    t.enterText(find.descendant(of: _id(id), matching: find.byType(TextField)), text);

/// The invitation is asked behind the header's connection button.
Future<void> _invite(WidgetTester t, String text) async {
  await t.tap(_id(HubOverviewIds.link));
  await t.pumpAndSettle();
  await _type(t, HubOverviewIds.invite, text);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('the task button adds the message to the hub inside the core', (t) async {
    final hub = FakeHub();
    await _openChat(t, hub);
    expect(hub.count('barechat_hub_open'), 0, reason: 'opened on first use only');
    await t.tap(find.byKey(const ValueKey('agent_hub_task')));
    await t.pumpAndSettle();
    expect(hub.tasks.single['title'], 'Do the thing');
    expect(hub.calls.first.$1, 'barechat_hub_open');
    expect(hub.calls.first.$2, ['/app-data/hub']);
    expect(find.textContaining('t1'), findsOneWidget);
  });

  testWidgets('a task error is shown in the snackbar', (t) async {
    final hub = FakeHub()..errors['barechat_hub_call'] = 'hub down';
    await _openChat(t, hub);
    await t.tap(find.byKey(const ValueKey('agent_hub_task')));
    await t.pumpAndSettle();
    expect(find.textContaining('hub down'), findsOneWidget);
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
      expect(find.text('write the report'), findsNothing);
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

  testWidgets('one project needs no chooser on a phone, two get one', (t) async {
    await _openPage(t, FakeHub(), size: const Size(390, 800));
    expect(find.byType(ChoiceChip), findsNothing);
    await t.pumpWidget(const SizedBox());
    await _openPage(t, FakeHub()..projects['other'] = 'Other', size: const Size(390, 800));
    expect(find.byType(ChoiceChip), findsNWidgets(2));
  });

  testWidgets('an empty hub offers to connect by name, under its line', (t) async {
    await _openPage(t, FakeHub(), size: const Size(390, 800));
    final line = find.text('No tasks yet.');
    final connect = find.text('Connect the fleet hub');
    expect(t.getTopLeft(connect).dy, greaterThan(t.getBottomLeft(line).dy));
  });

  testWidgets('joining shows the load in percent and then the sync state', (t) async {
    final hub = FakeHub()..joining = Completer<void>();
    await _openPage(t, hub);
    hub.state = {'state': 'syncing', 'done': 3, 'total': 12};
    await _invite(t, 'invite-text');
    await t.tap(_id(HubOverviewIds.connect));
    await t.pump(const Duration(milliseconds: 600));
    expect(_in(HubOverviewIds.syncState, 'Loading 25%'), findsOneWidget);
    hub.state = {'state': 'synced', 'joined': true, 'at': 1};
    hub.joining!.complete();
    await t.pumpAndSettle();
    expect(hub.calls.firstWhere((c) => c.$1 == 'barechat_hub_join').$2, ['invite-text']);
    expect(_in(HubOverviewIds.syncState, 'Synced'), findsOneWidget);
    expect(_id(HubOverviewIds.invite), findsNothing);
  });

  testWidgets('a failed join keeps the invitation out of the screen and the log', (t) async {
    const invite = '{"key":"s3cret-key-value","addr":"node.example:1"}';
    final hub = FakeHub()..errors['barechat_hub_join'] = 'bad invite s3cret-key-value in $invite';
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
    expect(find.textContaining('Could not connect the fleet hub: bad invite'), findsOneWidget);
    final shown = t.widgetList<Text>(find.byType(Text)).map((w) => '${w.data}').join('\n');
    expect('$shown\n${log.join('\n')}', isNot(contains('s3cret')));
    expect((await hub.core().status()).joined, isFalse);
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
    expect(_in(HubOverviewIds.syncState, 'Synced'), findsOneWidget);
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
    expect(find.text('The fleet hub refused the changes: over limit'), findsOneWidget);
    expect(_id(HubOverviewIds.invite), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the open count of a project is beside it', (t) async {
    final hub = FakeHub()..open['home'] = 7;
    await _openPage(t, hub);
    expect(find.text('7'), findsOneWidget);
  });

  testWidgets('a hub that cannot open says why', (t) async {
    final hub = FakeHub()..errors['barechat_hub_open'] = 'disk full';
    await _openPage(t, hub);
    expect(find.textContaining('disk full'), findsOneWidget);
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
