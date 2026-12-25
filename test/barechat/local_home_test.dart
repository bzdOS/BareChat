// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The app without a Matrix account is the app, not a stub: the shell of the
// signed-in app (tabs on a phone, rail + list + open chat when wide) holding the
// conversations with the agent as chats, with "Add account" as one more action.
// The route table is the real one; only the agent's store (and its key) is the
// test's.
import 'package:barechat/barechat/agent/domain/agent_client.dart'
    show AgentMessage;
import 'package:barechat/barechat/agent/domain/agent_log.dart';
import 'package:barechat/barechat/agent/domain/agent_provider.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/ui/agent_settings_page.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/app/settings_keys.dart' show PrefKeys;
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/app_settings_page.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show
        AgentChatKeys,
        AgentListEntryKeys,
        AppShellKeys,
        LocalHomeKeys,
        LoginKeys;
import 'package:barechat/config/routes.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

class _MemSecure extends FlutterSecureStorage {
  _MemSecure();
  final m = <String, String>{};
  @override
  Future<String?> read({
    required String key,
    dynamic iOptions,
    dynamic aOptions,
    dynamic lOptions,
    dynamic webOptions,
    dynamic mOptions,
    dynamic wOptions,
  }) async => m[key];
  @override
  Future<void> write({
    required String key,
    required String? value,
    dynamic iOptions,
    dynamic aOptions,
    dynamic lOptions,
    dynamic webOptions,
    dynamic mOptions,
    dynamic wOptions,
  }) async {
    m[key] = value!;
  }

  @override
  Future<void> delete({
    required String key,
    dynamic iOptions,
    dynamic aOptions,
    dynamic lOptions,
    dynamic webOptions,
    dynamic mOptions,
    dynamic wOptions,
  }) async {
    m.remove(key);
  }
}

const _phone = Size(800, 1600);
const _wide = Size(1280, 800);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _MemSecure secure;
  late AgentStore savedStore;
  late GoRouter router;

  setUp(() async {
    GoRouter.optionURLReflectsImperativeAPIs = true;
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'chat.barechat.barechat',
      version: 'test-version',
      buildNumber: '1',
      buildSignature: '',
    );
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    await AgentLog.reset();
    // The stub first: AppState.init() starts the backend, which must not be the
    // native one.
    BareChatBackend.enableTestMode();
    BareChatBackend.injectTestBackend(MockMatrixBackend());
    await AppState().init();
    await AppState().setLocalMode(false);
    secure = _MemSecure();
    savedStore = AgentStore.instance;
  });

  tearDown(() async {
    GoRouter.optionURLReflectsImperativeAPIs = false;
    await AppState().setLocalMode(false);
    AgentStore.instance = savedStore;
    BareChatBackend.resetBackend();
    BareChatBackend.disableTestMode();
    await AgentLog.reset();
  });

  /// A test of the shell. The agent's store is made in the test's own zone, not
  /// in setUp: a future made outside it is not run by the test's clock.
  void scenario(String name, Future<void> Function(WidgetTester t) body) {
    testWidgets(name, (t) async {
      AgentStore.instance = AgentStore(secure: secure);
      await body(t);
    });
  }

  /// The key of the default provider: the agent's rows are the chats then.
  void withKey() => secure.m['agent_api_key_v1'] = 'sk-test-fake';

  Future<void> open(
    WidgetTester t, {
    Size size = _phone,
    String at = '/bc/local',
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    router = GoRouter(initialLocation: at, routes: AppRoutes.routes);
    await t.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> resize(WidgetTester t, Size size) async {
    t.view.physicalSize = size;
    await t.pumpAndSettle();
  }

  /// Where the router is, a pushed page included.
  String where() => router.routeInformationProvider.value.uri.toString();

  String chatIdOf(String location) =>
      Uri.decodeComponent(location.substring('/bc/local/'.length));

  /// A conversation the user had before.
  Future<String> keepConversation(String title, String answer) async {
    final id = AgentStore.newId();
    await AgentStore.instance.saveConversation(id, AgentStore.newId(), [
      AgentMessage('user', title),
      AgentMessage('assistant', answer),
    ]);
    return id;
  }

  final headerTitle = find.descendant(
    of: find.byType(AppBar),
    matching: find.text('Chats'),
  );

  Future<void> chooseNoModel(String provider) async {
    const base = 'https://models.example.org/v1';
    final p = AgentProvider.byId(provider);
    await AgentStore.instance.saveKey('sk-test-fake', p, base);
    await AgentStore.instance.saveSelection(p, '', base);
    await AppState().setLocalMode(true);
  }

  group('a new dialog with the agent and no model chosen', () {
    for (final size in [_phone, const Size(1400, 900)]) {
      for (final provider in ['openrouter', 'custom']) {
        scenario('$provider ${size.width.toInt()}: from the list', (t) async {
          await chooseNoModel(provider);
          await open(t, size: size);
          await t.tap(find.byKey(AgentListEntryKeys.agentListEntry));
          await t.pumpAndSettle();
          expect(find.byKey(AgentChatKeys.agentInput), findsOneWidget);
          expect(find.byKey(AgentChatKeys.agentNoModel), findsOneWidget);
          expect(find.byKey(AgentChatKeys.agentChooseModel), findsOneWidget);
        });
      }
    }

    for (final provider in ['openrouter', 'custom']) {
      scenario('$provider: from the empty screen, by the rail button', (
        t,
      ) async {
        await chooseNoModel(provider);
        await open(t, size: const Size(1400, 900));
        await t.tap(find.byKey(AppShellKeys.railNewChat));
        await t.pumpAndSettle();
        expect(find.byKey(AgentChatKeys.agentNoModel), findsOneWidget);
        expect(find.byKey(AgentChatKeys.agentChooseModel), findsOneWidget);
      });
    }
  });

  group('start-up', () {
    scenario('no session and the choice not made: the sign-in form', (t) async {
      await open(t, at: '/');
      expect(find.byKey(LoginKeys.continueWithoutAccount), findsOneWidget);
      expect(find.byKey(LocalHomeKeys.localAddAccount), findsNothing);
    });

    scenario('no session and the choice made: the shell, not the form', (
      t,
    ) async {
      await AppState().setLocalMode(true);
      await open(t, at: '/');
      expect(where(), '/bc/local');
      expect(find.byKey(LocalHomeKeys.localAddAccount), findsOneWidget);
      expect(find.byKey(LoginKeys.signIn), findsNothing);
    });

    scenario('the choice is read from the saved preferences at start', (
      t,
    ) async {
      SharedPreferences.setMockInitialValues({
        'whats_new_seen_version': 'test-version',
        PrefKeys.localMode: true,
      });
      await AppState().init();
      expect(AppState().localMode, isTrue);
    });

    scenario(
      'from the form: continue without an account opens the shell with the same rows',
      (t) async {
        withKey();
        await open(t, at: '/');
        await t.tap(find.byKey(LoginKeys.continueWithoutAccount));
        await t.pumpAndSettle();
        expect(where(), '/bc/local');
        expect(headerTitle, findsOneWidget);
        expect(find.byKey(AgentListEntryKeys.agentListEntry), findsOneWidget);
        expect(find.byKey(LocalHomeKeys.localAddAccount), findsOneWidget);
      },
    );
  });

  group('the chats tab on a phone', () {
    scenario(
      'is the list of the app: header, search, tabs below, the way to add an account',
      (t) async {
        await open(t);
        expect(headerTitle, findsOneWidget);
        expect(find.byKey(AppShellKeys.tabBar), findsOneWidget);
        expect(find.byKey(AppShellKeys.rail), findsNothing);
        expect(find.byKey(LocalHomeKeys.localSearch), findsOneWidget);
        expect(find.byKey(LocalHomeKeys.localAddAccountAction), findsOneWidget);
        expect(find.byKey(LocalHomeKeys.localAddAccount), findsOneWidget);
        expect(
          find.text('Chats with people, groups and rooms on Matrix'),
          findsOneWidget,
        );
      },
    );

    scenario('with no key the agent is a row that asks for one', (t) async {
      await open(t);
      expect(
        find.byKey(AgentListEntryKeys.agentListEntrySetup),
        findsOneWidget,
      );
      expect(
        find.text('Add an API key to chat with the agent'),
        findsOneWidget,
      );
      await t.tap(find.byKey(AgentListEntryKeys.agentListEntrySetup));
      await t.pumpAndSettle();
      expect(find.byType(AgentSettingsPage), findsOneWidget);
    });

    scenario(
      'with a key and no conversation: one row; it opens a chat of its own page',
      (t) async {
        withKey();
        await open(t);
        await t.tap(find.byKey(AgentListEntryKeys.agentListEntry));
        await t.pumpAndSettle();
        expect(where(), startsWith('/bc/local/'));
        expect(find.byKey(AgentChatKeys.agentInput), findsOneWidget);
        // The chat alone: no tabs under it.
        expect(find.byKey(AppShellKeys.tabBar), findsNothing);
        expect(find.byKey(AgentChatKeys.agentSignedOutNote), findsOneWidget);

        await t.tap(find.byKey(AgentChatKeys.agentBack));
        await t.pumpAndSettle();
        expect(where(), '/bc/local');
        expect(find.byKey(AppShellKeys.tabBar), findsOneWidget);
        expect(find.byKey(AgentListEntryKeys.agentListEntry), findsOneWidget);
      },
    );

    scenario(
      'a conversation is a row like a room: name, last words, and a row for a new chat',
      (t) async {
        withKey();
        final id = await keepConversation('plan my week', 'here is the plan');
        await open(t);
        expect(
          find.byKey(AgentListEntryKeys.agentListChat(id)),
          findsOneWidget,
        );
        expect(find.text('AI agent: plan my week'), findsOneWidget);
        expect(find.text('here is the plan'), findsOneWidget);
        expect(find.byKey(AgentListEntryKeys.agentListNewChat), findsOneWidget);

        await t.tap(find.byKey(AgentListEntryKeys.agentListChat(id)));
        await t.pumpAndSettle();
        expect(where(), '/bc/local/$id');
        // What was said is there.
        expect(find.text('plan my week'), findsOneWidget);
        expect(find.text('here is the plan'), findsOneWidget);
      },
    );

    scenario('the new chat row opens an empty chat under a fresh id', (
      t,
    ) async {
      withKey();
      final id = await keepConversation('plan my week', 'here is the plan');
      await open(t);
      await t.tap(find.byKey(AgentListEntryKeys.agentListNewChat));
      await t.pumpAndSettle();
      expect(where(), startsWith('/bc/local/'));
      expect(chatIdOf(where()), isNot(id));
      expect(find.text('Say hello to your agent.'), findsOneWidget);
    });

    scenario('search narrows the chats; what is not a chat steps aside', (
      t,
    ) async {
      withKey();
      await keepConversation('plan my week', 'here is the plan');
      await keepConversation('recipe for soup', 'boil water');
      await open(t);
      expect(find.byKey(LocalHomeKeys.localAddAccount), findsOneWidget);

      await t.enterText(find.byKey(LocalHomeKeys.localSearch), 'soup');
      await t.pumpAndSettle();
      expect(find.text('AI agent: recipe for soup'), findsOneWidget);
      expect(find.text('AI agent: plan my week'), findsNothing);
      expect(find.byKey(LocalHomeKeys.localAddAccount), findsNothing);
      expect(find.byKey(AgentListEntryKeys.agentListNewChat), findsNothing);

      await t.tap(find.byTooltip('Clear search'));
      await t.pumpAndSettle();
      expect(find.text('AI agent: plan my week'), findsOneWidget);
      expect(find.text('AI agent: recipe for soup'), findsOneWidget);
      expect(find.byKey(LocalHomeKeys.localAddAccount), findsOneWidget);
    });

    scenario(
      'a window opened on the chat address: the chat alone, Back goes to the list',
      (t) async {
        withKey();
        final id = await keepConversation('plan my week', 'here is the plan');
        await open(t, at: '/bc/local/$id');
        expect(find.byKey(AgentChatKeys.agentInput), findsOneWidget);
        expect(find.byKey(AppShellKeys.tabBar), findsNothing);
        await t.tap(find.byKey(AgentChatKeys.agentBack));
        await t.pumpAndSettle();
        expect(where(), '/bc/local');
        expect(
          find.byKey(AgentListEntryKeys.agentListChat(id)),
          findsOneWidget,
        );
      },
    );
  });

  group('add an account', () {
    scenario(
      'the header action opens the form for one more account; Close returns to the shell',
      (t) async {
        await open(t);
        await t.tap(find.byKey(LocalHomeKeys.localAddAccountAction));
        await t.pumpAndSettle();
        expect(where(), '/bc/login?add=1');
        expect(find.byKey(LoginKeys.addAccountClose), findsOneWidget);
        // Nobody is signed in: the note speaks of the chats with the agent.
        expect(
          find.textContaining('chats with the AI agent stay on this device'),
          findsOneWidget,
        );
        expect(find.byKey(LoginKeys.continueWithoutAccount), findsNothing);

        await t.tap(find.byKey(LoginKeys.addAccountClose));
        await t.pumpAndSettle();
        expect(where(), '/bc/local');
        expect(headerTitle, findsOneWidget);
      },
    );

    scenario('the row of the list does the same', (t) async {
      await open(t);
      await t.tap(find.byKey(LocalHomeKeys.localAddAccount));
      await t.pumpAndSettle();
      expect(where(), '/bc/login?add=1');
    });
  });

  group('the other tabs', () {
    scenario('discover says what an account gives and offers one', (t) async {
      await open(t);
      await t.tap(find.byKey(AppShellKeys.tabDirectory));
      await t.pumpAndSettle();
      expect(find.byKey(LocalHomeKeys.localDirectoryNote), findsOneWidget);
      await t.tap(find.byKey(LocalHomeKeys.localDirectoryAddAccount));
      await t.pumpAndSettle();
      expect(where(), '/bc/login?add=1');
    });

    scenario(
      'settings: the agent key, the app settings and the version need no account',
      (t) async {
        await open(t);
        await t.tap(find.byKey(AppShellKeys.tabSettings));
        await t.pumpAndSettle();
        expect(
          find.byKey(LocalHomeKeys.localSettingsAddAccount),
          findsOneWidget,
        );
        expect(find.byKey(LocalHomeKeys.localSettingsAbout), findsOneWidget);

        await t.tap(find.byKey(LocalHomeKeys.localSettingsAgent));
        await t.pumpAndSettle();
        expect(find.byType(AgentSettingsPage), findsOneWidget);
        await t.pageBack();
        await t.pumpAndSettle();

        await t.tap(find.byKey(LocalHomeKeys.localSettingsApp));
        await t.pumpAndSettle();
        expect(find.byType(BCAppSettings), findsOneWidget);
        await t.pageBack();
        await t.pumpAndSettle();

        await t.tap(find.byKey(LocalHomeKeys.localSettingsAddAccount));
        await t.pumpAndSettle();
        expect(where(), '/bc/login?add=1');
      },
    );
  });

  group('a wide window', () {
    scenario(
      'rail, list and pane; a chat opens in the pane, the route stays, the back arrow closes it',
      (t) async {
        withKey();
        final id = await keepConversation('plan my week', 'here is the plan');
        await open(t, size: _wide);
        expect(find.byKey(AppShellKeys.rail), findsOneWidget);
        expect(find.byKey(AppShellKeys.tabBar), findsNothing);
        expect(find.byKey(AppShellKeys.chatPaneEmpty), findsOneWidget);

        await t.tap(find.byKey(AgentListEntryKeys.agentListChat(id)));
        await t.pumpAndSettle();
        expect(where(), '/bc/local');
        expect(find.byKey(AppShellKeys.chatPaneEmpty), findsNothing);
        expect(find.byKey(AgentChatKeys.agentInput), findsOneWidget);
        // The list stays beside the chat.
        expect(
          find.byKey(AgentListEntryKeys.agentListChat(id)),
          findsOneWidget,
        );
        expect(find.byKey(LocalHomeKeys.localAddAccount), findsOneWidget);

        await t.tap(find.byKey(AgentChatKeys.agentBack));
        await t.pumpAndSettle();
        expect(find.byKey(AppShellKeys.chatPaneEmpty), findsOneWidget);
        expect(find.byKey(AgentChatKeys.agentInput), findsNothing);
      },
    );

    scenario('the rail button opens a new chat in the pane', (t) async {
      withKey();
      await open(t, size: _wide);
      await t.tap(find.byKey(AppShellKeys.railNewChat));
      await t.pumpAndSettle();
      expect(where(), '/bc/local');
      expect(find.byKey(AgentChatKeys.agentInput), findsOneWidget);
    });

    scenario(
      'the window narrows with a chat open: the chat goes to a page of its own',
      (t) async {
        withKey();
        final id = await keepConversation('plan my week', 'here is the plan');
        await open(t, size: _wide);
        await t.tap(find.byKey(AgentListEntryKeys.agentListChat(id)));
        await t.pumpAndSettle();
        expect(where(), '/bc/local');

        await resize(t, _phone);
        expect(where(), '/bc/local/$id');
        expect(find.byKey(AgentChatKeys.agentInput), findsOneWidget);
        expect(find.byKey(AppShellKeys.tabBar), findsNothing);
      },
    );

    scenario(
      'a window opened on the chat address: the chat is in the pane beside the list',
      (t) async {
        withKey();
        final id = await keepConversation('plan my week', 'here is the plan');
        await open(t, size: _wide, at: '/bc/local/$id');
        expect(find.byKey(AppShellKeys.rail), findsOneWidget);
        expect(find.byKey(AgentChatKeys.agentInput), findsOneWidget);
        expect(
          find.byKey(AgentListEntryKeys.agentListChat(id)),
          findsOneWidget,
        );
      },
    );
  });
}
