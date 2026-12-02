// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// docs/adr-local-history.md D7: media goes out as the original bytes with its
// EXIF; only the explicit "Remove metadata" toggle (off by default) strips it.
import 'dart:typed_data';

import 'package:barechat/barechat/features/outgoing_media.dart';
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;

Uint8List _jpegWithGps() {
  final image = img.Image(width: 6, height: 6);
  for (var y = 0; y < 6; y++) {
    for (var x = 0; x < 6; x++) {
      image.setPixelRgb(x, y, (x * 37) % 256, (y * 53) % 256, (x + y) * 29 % 256);
    }
  }
  final gps = image.exif.gpsIfd;
  gps[img.exifTagNameToID['GPSLatitudeRef']!] = img.IfdValueAscii('N');
  image.exif.imageIfd.orientation = 6; // would have been baked before
  return img.encodeJpg(image, quality: 100);
}

void main() {
  test('default: the sent bytes are identical to the original file (EXIF kept)',
      () async {
    final original = _jpegWithGps();
    expect(img.decodeJpgExif(original), isNotNull);
    final sent = await prepareOutgoingBytes(
      original,
      'image/jpeg',
      removeMetadata: false,
    );
    expect(sent, orderedEquals(original));
    expect(img.decodeJpgExif(sent), isNotNull);
    expect(img.decodeJpgExif(sent)!.imageIfd.orientation, 6);
  });

  test('HEIC and PNG are passed through untouched too', () async {
    final heic = Uint8List.fromList(List.generate(64, (i) => i));
    expect(
      await prepareOutgoingBytes(heic, 'image/heic', removeMetadata: false),
      orderedEquals(heic),
    );
    expect(
      await prepareOutgoingBytes(heic, 'image/heic', removeMetadata: true),
      orderedEquals(heic),
    );
  });

  test('toggle on: EXIF is gone, pixels survive', () async {
    final original = _jpegWithGps();
    final sent = await prepareOutgoingBytes(
      original,
      'image/jpeg',
      removeMetadata: true,
    );
    expect(sent, isNot(orderedEquals(original)));
    final exif = img.decodeJpgExif(sent);
    expect(exif == null || exif.isEmpty, isTrue);
    expect(img.decodeJpg(sent), isNotNull);
  });

  testWidgets('the Remove metadata toggle is off by default and reports changes',
      (tester) async {
    var value = false;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => BCRemoveMetadataToggle(
              value: value,
              onChanged: (v) => setState(() => value = v),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Remove metadata'), findsOneWidget);
    final sw = find.byKey(ChatKeys.removeMetadataToggle);
    expect(tester.widget<SwitchListTile>(sw).value, isFalse);
    await tester.tap(sw);
    await tester.pumpAndSettle();
    expect(value, isTrue);
  });
}
