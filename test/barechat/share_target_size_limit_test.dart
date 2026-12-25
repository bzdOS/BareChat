// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-049: a file shared into BareChat through the OS share sheet is
// checked against the homeserver upload limit before it is read or uploaded.
import 'dart:io';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/share_intent_handler.dart';
import 'package:barechat/barechat/ui/share_target_page.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_app_container.dart';

class _Fake implements MatrixBackend {
  _Fake({this.limitDelay = Duration.zero});

  /// How long the homeserver limit lookup takes to answer.
  final Duration limitDelay;
  int uploads = 0;

  @override
  String? get userId => '@me:localhost';

  @override
  Future<int> mediaUploadLimit() async {
    await Future<void>.delayed(limitDelay);
    return 1000;
  }

  @override
  Future<Map<String, dynamic>?> uploadMediaForRoom(
    String roomId,
    List<int> data,
    String mimeType, {
    String? filename,
  }) async {
    uploads++;
    return null; // the page then reports 'upload failed'
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _share(
  WidgetTester tester,
  _Fake fake,
  int size, {
  bool letLimitLand = true,
  bool ownFile = false,
  bool copied = false,
  void Function(File)? shared,
}) async {
  SharedPreferences.setMockInitialValues({});
  BareChatBackend.injectTestBackend(fake);
  addTearDown(BareChatBackend.resetBackend);
  BareChatBackend().syncStoreForTest.merge([
    BCRoom('!r:localhost', name: 'scn-room', memberCount: 2),
  ]);
  final dir = shareTestDir('share_size_');
  addTearDown(() => dir.deleteSync(recursive: true));
  final app = fakeAppContainer(dir);
  final where = copied
      ? '$app/cache/shared_in/one'
      : ownFile
      ? '$app/files'
      : dir.path;
  Directory(where).createSync(recursive: true);
  final f = File('$where/big.bin')..writeAsBytesSync(List.filled(size, 1));
  shared?.call(f);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BCShareTargetPage(
        files: [
          SharedMediaFile(
            path: f.path,
            type: SharedMediaType.file,
            mimeType: 'application/octet-stream',
          ),
        ],
      ),
    ),
  );
  if (letLimitLand) {
    await tester.pumpAndSettle();
    // let the background limit fetch land
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  } else {
    // a few frames for the room list, well inside the lookup's delay
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
  }
  await tester.tap(find.text('scn-room'));
  // real file IO needs the real event loop, not the fake-async zone
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('closing the page removes the copy of the transfer', (
    tester,
  ) async {
    late File copy;
    await _share(tester, _Fake(), 10, copied: true, shared: (f) => copy = f);
    expect(copy.existsSync(), isTrue, reason: 'a failed send keeps it');
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(copy.existsSync(), isFalse);
  });

  testWidgets('a file of the app itself is not read or uploaded', (
    tester,
  ) async {
    final fake = _Fake();
    await _share(tester, fake, 10, ownFile: true);
    expect(fake.uploads, 0);
  });

  // covers: REQ-CHAT-049
  testWidgets('an oversize shared file shows the size error and uploads nothing',
      (tester) async {
    final fake = _Fake();
    await _share(tester, fake, 1001);
    expect(find.textContaining('over the'), findsOneWidget);
    expect(fake.uploads, 0);
  });

  // covers: REQ-CHAT-049
  testWidgets('a shared file exactly at the limit is uploaded once',
      (tester) async {
    final fake = _Fake();
    await _share(tester, fake, 1000);
    expect(fake.uploads, 1);
    expect(find.textContaining('over the'), findsNothing);
  });

  // covers: REQ-CHAT-049
  testWidgets(
      'a room tapped before the limit lookup answers still gets the size check',
      (tester) async {
    final fake = _Fake(limitDelay: const Duration(milliseconds: 200));
    await _share(tester, fake, 1001, letLimitLand: false);
    expect(find.textContaining('over the'), findsOneWidget);
    expect(fake.uploads, 0);
  });
}
