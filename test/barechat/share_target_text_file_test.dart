// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MEDIA-041: a shared text file goes into the room as a file, never as a
// message holding its path; shared text stays text; a file that could not be
// read is reported without a path.
@TestOn('linux || mac-os')
library;

import 'dart:convert';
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
  /// The body of every text message and the name of every uploaded file.
  final List<String> texts = [];
  final List<String?> files = [];

  @override
  String? get userId => '@me:s';

  @override
  Future<int> mediaUploadLimit() async => 1 << 20;

  @override
  Future<Map<String, dynamic>?> uploadMediaForRoom(
    String roomId,
    List<int> data,
    String mimeType, {
    String? filename,
  }) async {
    files.add(filename);
    return {'url': 'mxc://s/x'};
  }

  @override
  Future<String?> sendMessage(
    String roomId,
    String body, {
    String? sendToken,
  }) async {
    final content = jsonDecode(body) as Map<String, dynamic>;
    if (content['msgtype'] == 'm.text') texts.add('${content['body']}');
    return r'$sent';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<_Fake> _send(
  WidgetTester tester,
  List<SharedMediaFile> Function(String copies) shared,
) async {
  SharedPreferences.setMockInitialValues({});
  final fake = _Fake();
  BareChatBackend.injectTestBackend(fake);
  addTearDown(BareChatBackend.resetBackend);
  BareChatBackend().syncStoreForTest.merge([
    BCRoom('!r:s', name: 'room', memberCount: 2),
  ]);
  final root = shareTestDir('share_text_');
  addTearDown(() => root.deleteSync(recursive: true));
  final copies = '${fakeAppContainer(root)}/cache/shared_in/one';
  Directory(copies).createSync(recursive: true);
  final files = shared(copies);
  for (final f in files) {
    if (f.path.startsWith(copies) && !File(f.path).existsSync()) {
      File(f.path).writeAsStringSync('a,b');
    }
  }
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BCShareTargetPage(files: files),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byType(ListTile).first);
  // Real file IO runs on the real event loop, not the fake clock, and the
  // files go one after another: wait for the transfer itself — every file
  // sent, or the failure shown — instead of a fixed count of pumps, which
  // under the full suite's load ran out with the second file still in
  // flight ('several of them go as files': expected [a.txt, b.csv], got
  // [a.txt], the one failure of the trunk headless gate).
  final l10n = L10n.of(tester.element(find.byType(BCShareTargetPage)));
  final failure = l10n.shareTargetFailedToShare(
    l10n.couldNotReadSelectedFile,
  );
  for (var i = 0; i < 300; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 30));
    final shown = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data);
    if (fake.texts.length + fake.files.length >= files.length ||
        shown.contains(failure)) {
      break;
    }
  }
  return fake;
}

void main() {
  SharedMediaFile typed(String path) =>
      SharedMediaFile(path: path, type: SharedMediaType.text);

  testWidgets('shared text stays text', (tester) async {
    final fake = await _send(tester, (_) => [typed('/help, see a.txt')]);
    expect(fake.texts, ['/help, see a.txt']);
    expect(fake.files, isEmpty);
  });

  for (final name in ['a.txt', 'b.csv', 'c.html', 'd.vcf']) {
    testWidgets('$name typed as text goes as a file', (tester) async {
      final fake = await _send(tester, (copies) => [typed('$copies/$name')]);
      expect(fake.texts, isEmpty);
      expect(fake.files, [name]);
    });
  }

  // the Android side hands on the bare name of a file it could not copy; a
  // copy that cannot be opened fails only when its bytes are read
  for (final unreadable in ['not copied', 'not opened']) {
    testWidgets('a file $unreadable is reported without a path', (
      tester,
    ) async {
      final fake = await _send(tester, (copies) {
        final path = '$copies/blob.bin';
        if (unreadable == 'not copied') {
          return [
            SharedMediaFile(path: 'blob.bin', type: SharedMediaType.file),
          ];
        }
        File(path).writeAsStringSync('a');
        Process.runSync('chmod', ['000', path]);
        return [SharedMediaFile(path: path, type: SharedMediaType.file)];
      });
      expect(fake.files, isEmpty);
      expect(fake.texts, isEmpty);
      final l10n = L10n.of(tester.element(find.byType(BCShareTargetPage)));
      final shown = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data)
          .toList();
      expect(
        shown,
        contains(l10n.shareTargetFailedToShare(l10n.couldNotReadSelectedFile)),
      );
    });
  }

  testWidgets('several of them go as files', (tester) async {
    final fake = await _send(
      tester,
      (copies) => [typed('$copies/a.txt'), typed('$copies/b.csv')],
    );
    expect(fake.texts, isEmpty);
    expect(fake.files, ['a.txt', 'b.csv']);
  });
}
