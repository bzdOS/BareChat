// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A multi-image message is three full-size previews tall. The Linux
// scenario's name-wait failed on the first of three because the message
// list's default cache extent left it unbuilt: its caption was never in
// the semantics tree. This guards the class (tall media at the far edge
// of the build window), not one message: a limited window, the list at
// its bottom, and every preview's file name must be reachable.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'b3_chat_view_harness.dart';
import 'support/semantics.dart';

BCEvent _preview(int i) {
  final name = 'wl-multi$i-1.jpg';
  return BCEvent(
    '\$mm$i',
    senderId: '@bob:localhost',
    senderName: 'Bob',
    body: name,
    messageType: 'm.image',
    eventType: 'm.room.message',
    originServerTs: DateTime.now().millisecondsSinceEpoch - (4 - i) * 1000,
    content: <String, dynamic>{
      'body': name,
      'msgtype': 'm.image',
      'filename': name,
      'url': 'mxc://example.invalid/multi$i',
      'info': {'mimetype': 'image/jpeg', 'w': 640, 'h': 480, 'size': 10},
    },
  );
}

/// The three previews, newest first as the timeline hands them over.
class _MultiPreviewBackend extends B3ChatBackend {
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult([
    for (var i = 3; i >= 1; i--) _preview(i),
  ], end: '');
}

/// Serves one real PNG to the image widgets instead of the test binding's
/// always-400 mock client, so a preview lays out at its decoded aspect
/// ratio (the full-size case the scenario saw) instead of the 120px error
/// card. Only what Image.network touches is implemented.
class _FakeHttpClient implements HttpClient {
  _FakeHttpClient(this.bytes);

  final Uint8List bytes;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _FakeRequest(bytes);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('HttpClient.${invocation.memberName}');
}

class _FakeRequest implements HttpClientRequest {
  _FakeRequest(this.bytes);

  final Uint8List bytes;

  @override
  final HttpHeaders headers = _FakeHeaders();

  @override
  Future<HttpClientResponse> close() async => _FakeResponse(bytes);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('HttpClientRequest.${invocation.memberName}');
}

class _FakeHeaders implements HttpHeaders {
  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('HttpHeaders.${invocation.memberName}');
}

class _FakeResponse implements HttpClientResponse {
  _FakeResponse(this.bytes);

  final Uint8List bytes;

  @override
  int get statusCode => HttpStatus.ok;

  @override
  int get contentLength => bytes.length;

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(bytes).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('HttpClientResponse.${invocation.memberName}');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
    await BareChatBackend().init();
  });

  testWidgets('three full-size previews are all reachable in semantics', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final png = File('assets/logo/img/logo.png').readAsBytesSync();
    debugNetworkImageHttpClientProvider = () => _FakeHttpClient(png);
    final handle = tester.ensureSemantics();
    B3NoopRecordPlatform();
    BareChatBackend.injectTestBackend(_MultiPreviewBackend());
    addTearDown(BareChatBackend.resetBackend);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: '!r:localhost'),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    // The image decode is real engine work: give it real time, then pump
    // the rebuild that lays the preview out at its aspect ratio.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    final dump = <String>[];
    void walk(SemanticsNode n) {
      final d = n.getSemanticsData();
      dump.add('node ${n.id} label="${d.label}" value="${d.value}"');
      n.visitChildren((c) {
        walk(c);
        return true;
      });
    }

    walk(rootSemanticsNodeOf(tester));
    handle.dispose();
    debugNetworkImageHttpClientProvider = null;
    final all = dump.join('\n');
    for (var i = 1; i <= 3; i++) {
      expect(
        all,
        contains('wl-multi$i-1.jpg'),
        reason: 'preview $i is outside the message list build window:\n$all',
      );
    }
  });
}
