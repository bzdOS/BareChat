// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-EMOJI-004 / REQ-MEDIA-073: the sticker manager's zip import used to skip
// .jpg/.jpeg entries silently. A pack holding a "HOLIDAY.JPG" (upper-case
// extension), a .jpeg, a .png and a .txt must upload the three images with
// their exact bytes (sha256 computed here by package:crypto, the JPEG fixtures
// were hashed outside Dart too, see sticker_scenario_fixtures.dart) as the
// right mime types, and skip only the .txt. The photo route shares the
// importer: two picked photos are uploaded unchanged as well.
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/features/linux_file_picker.dart';
import 'package:barechat/barechat/ui/sticker_manager.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/media_scenario_fixtures.dart';
import 'support/sticker_scenario_fixtures.dart';

class _UploadBackend implements MatrixBackend {
  final calls = <String>[];
  @override
  Future<String?> uploadMedia(List<int> data, String mimeType,
      {String? filename}) async {
    calls.add('$filename|${data.length}|${sha256Hex(data)}|$mimeType');
    return 'mxc://localhost/u${calls.length}';
  }

  @override
  String? get userId => null;
  @override
  String? getAccessTokenSync() => null;
  @override
  Future<String?> getUserImagePack() async => null;
  @override
  Future<String?> getRoomImagePack(String roomId) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _UploadBackend backend;
  late PickerArm arm;
  FilePicker? saved;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppState().clearImportedPacks();
    backend = _UploadBackend();
    BareChatBackend.injectTestBackend(backend);
    registerStickerFixtures();
    arm = PickerArm();
    try {
      saved = FilePicker.platform;
    } on Error {
      saved = null;
    }
    final fake = WithDataHonoringFilePicker(arm);
    FilePicker.platform = fake;
    LinuxFilePickerWithParent.debugPickerOverride = fake;
  });
  tearDown(() {
    LinuxFilePickerWithParent.debugPickerOverride = null;
    if (saved != null) FilePicker.platform = saved!;
    BareChatBackend.resetBackend();
  });

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Scaffold(body: BCStickerManager()),
    ));
    await tester.pumpAndSettle();
  }

  // bounded pumps: the importing state shows a spinner, pumpAndSettle never ends
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> finishImport(WidgetTester tester) async {
    await settle(tester);
    await tester.tap(find.text('Ok'));
    await settle(tester);
    await tester.tap(find.text('Skip'));
    await settle(tester);
  }

  testWidgets('zip route uploads .JPG and .jpeg entries, skips only the .txt',
      (tester) async {
    final zip = Uint8List.fromList(ZipEncoder().encode(Archive()
      ..addFile(ArchiveFile('HOLIDAY.JPG', beachPhotoJpg.length, beachPhotoJpg))
      ..addFile(ArchiveFile('cat.jpeg', catPhotoJpg.length, catPhotoJpg))
      ..addFile(ArchiveFile('own.png', ownPhotoPng.length, ownPhotoPng))
      ..addFile(ArchiveFile('notes.txt', 3, [1, 2, 3]))));
    pickableFiles['jpeg-pack.zip'] = zip;
    arm.files = ['jpeg-pack.zip'];
    await open(tester);
    await tester.tap(find.byTooltip('Import sticker pack (.zip)').first);
    await finishImport(tester);
    expect(backend.calls, [
      'HOLIDAY.JPG|${beachPhotoJpg.length}|${sha256Hex(beachPhotoJpg)}|image/jpeg',
      'cat.jpeg|${catPhotoJpg.length}|${sha256Hex(catPhotoJpg)}|image/jpeg',
      'own.png|${ownPhotoPng.length}|${sha256Hex(ownPhotoPng)}|image/png',
    ]);
  });

  testWidgets('photo route uploads the picked JPEGs unchanged', (tester) async {
    arm.files = [beachPhotoName, catPhotoName];
    await open(tester);
    await tester.tap(find.byTooltip('Make stickers from your photos (JPEG, PNG)').first);
    await finishImport(tester);
    expect(backend.calls, [
      '$beachPhotoName|${beachPhotoJpg.length}|${sha256Hex(beachPhotoJpg)}|image/jpeg',
      '$catPhotoName|${catPhotoJpg.length}|${sha256Hex(catPhotoJpg)}|image/jpeg',
    ]);
  });
}
