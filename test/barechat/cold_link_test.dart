// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The link that started a closed app reaches it once, waits for the login and
// is followed again when clicked again.

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/features/deep_links.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../mocks/mock_matrix_backend.dart';

const _messages = MethodChannel('com.llfbandit.app_links/messages');
const _events = EventChannel('com.llfbandit.app_links/events');
const _link = 'matrix:u/alice:example.org';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  MockStreamHandlerEventSink? sink;
  String? cold;
  final opened = <String>[];
  void navigate(String id, [String? event]) => opened.add(id);
  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 20));

  setUp(() {
    opened.clear();
    cold = _link;
    messenger.setMockMethodCallHandler(_messages, (call) async => cold);
    // what the Windows, Android and Apple plugins do: say the link that
    // started the app to the first listener as well
    messenger.setMockStreamHandler(
      _events,
      MockStreamHandler.inline(
        onListen: (_, events) {
          sink = events;
          if (cold != null) events.success(cold);
        },
      ),
    );
  });
  tearDown(() async {
    await DeepLinkHandler.instance.debugStop();
    debugDefaultTargetPlatformOverride = null;
    BareChatBackend.resetBackend();
  });

  void signIn() => BareChatBackend.injectTestBackend(
    MockMatrixBackend()..fakeLogin('a', 'https://one.example'),
  );

  test('signed in: opened once, and again when clicked again', () async {
    signIn();
    DeepLinkHandler.instance.start(navigate);
    await settle();
    expect(opened, ['@alice:example.org']);
    sink!.success(_link);
    await settle();
    expect(opened, hasLength(2));
  });

  test('before the login it waits, then opens once', () async {
    DeepLinkHandler.instance.start(navigate);
    await settle();
    expect(opened, isEmpty);
    signIn();
    DeepLinkHandler.instance.onLoggedIn(navigate);
    DeepLinkHandler.instance.onLoggedIn(navigate);
    expect(opened, ['@alice:example.org']);
  });

  test('Linux: the command line is the only source of the cold link', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    cold = null;
    signIn();
    DeepLinkHandler.instance.launchedWith(const [_link]);
    DeepLinkHandler.instance.start(navigate);
    await settle();
    expect(opened, ['@alice:example.org']);
  });

  test(
    'elsewhere the command line adds nothing to what the plugin says',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      signIn();
      DeepLinkHandler.instance.launchedWith(const [_link]);
      DeepLinkHandler.instance.start(navigate);
      await settle();
      expect(opened, ['@alice:example.org']);
    },
  );
}
