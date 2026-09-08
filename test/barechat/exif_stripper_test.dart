// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:typed_data';

import 'package:barechat/barechat/features/exif_stripper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ExifStripper', () {
    // covers: REQ-MEDIA-027
  test('strips EXIF from JPEG', () async {
      // Craft minimal JPEG with EXIF APP1 marker
      final withExif = _jpegWithExif();
      final stripped = await ExifStripper.strip(withExif);
      expect(stripped, isNotNull);
      expect(stripped!.length, lessThan(withExif.length));
      // Verify EXIF header is gone (APP1 segment removed entirely)
      expect(stripped, isNot(contains([0x45, 0x78, 0x69, 0x66])));
    });

    test('passes through JPEG without EXIF', () async {
      final clean = _jpegWithoutExif();
      final result = await ExifStripper.strip(clean);
      expect(result, isNotNull);
      expect(result!.length, equals(clean.length));
    });

    test('handles null input', () async {
      final result = await ExifStripper.strip(null);
      expect(result, isNull);
    });

    test('passes through non-JPEG data', () async {
      final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47]);
      final result = await ExifStripper.strip(png);
      expect(result, isNotNull);
      expect(result!.length, equals(4));
    });
  });

  // covers: REQ-MEDIA-043
  group('ExifStripper.readOrientation (REQ-MEDIA-043)', () {
    test('returns 1 (normal) for a JPEG with no APP1/Exif segment', () {
      expect(ExifStripper.readOrientation(_jpegWithoutExif()), 1);
    });

    test('returns 1 for non-JPEG data', () {
      expect(ExifStripper.readOrientation(Uint8List.fromList([0x89, 0x50, 0x4E, 0x47])), 1);
    });

    test('returns 1 when the APP1 segment has no real Exif/TIFF payload', () {
      expect(ExifStripper.readOrientation(_jpegWithExif()), 1);
    });

    for (final orientation in [1, 2, 3, 4, 5, 6, 7, 8]) {
      test('reads orientation $orientation from a little-endian (Intel) TIFF header', () {
        final jpeg = _jpegWithOrientation(orientation, bigEndian: false);
        expect(ExifStripper.readOrientation(jpeg), orientation);
      });

      test('reads orientation $orientation from a big-endian (Motorola) TIFF header', () {
        final jpeg = _jpegWithOrientation(orientation, bigEndian: true);
        expect(ExifStripper.readOrientation(jpeg), orientation);
      });
    }

    test('is unaffected by an unrelated APP0/JFIF segment before APP1', () {
      final buf = BytesBuilder();
      buf.add([0xFF, 0xD8]); // SOI
      // APP0/JFIF segment, deliberately not APP1, to make sure the walker
      // correctly skips over it via its length field on the way to APP1.
      final jfif = Uint8List.fromList([0x4A, 0x46, 0x49, 0x46, 0x00, 1, 2, 0, 0, 0, 0, 0, 0]);
      final jfifLen = jfif.length + 2;
      buf.add([0xFF, 0xE0, (jfifLen >> 8) & 0xFF, jfifLen & 0xFF]);
      buf.add(jfif);
      buf.add(_exifSegmentBytes(6, bigEndian: false));
      buf.add([0xFF, 0xD9]);
      expect(ExifStripper.readOrientation(buf.toBytes()), 6);
    });
  });
}

/// Builds SOI + APP1(Exif, orientation) + EOI.
Uint8List _jpegWithOrientation(int orientation, {required bool bigEndian}) {
  final buf = BytesBuilder();
  buf.add([0xFF, 0xD8]);
  buf.add(_exifSegmentBytes(orientation, bigEndian: bigEndian));
  buf.add([0xFF, 0xD9]);
  return buf.toBytes();
}

/// The APP1 marker + length + 'Exif\0\0' + a minimal single-entry TIFF IFD0
/// carrying just the Orientation tag (0x0112).
Uint8List _exifSegmentBytes(int orientation, {required bool bigEndian}) {
  int u16(int v) => v & 0xFFFF;
  List<int> b16(int v) => bigEndian ? [(v >> 8) & 0xFF, v & 0xFF] : [v & 0xFF, (v >> 8) & 0xFF];
  List<int> b32(int v) =>
      bigEndian ? [(v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF]
                : [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];

  final tiff = BytesBuilder();
  tiff.add(bigEndian ? [0x4D, 0x4D] : [0x49, 0x49]);
  tiff.add(b16(42));
  tiff.add(b32(8)); // IFD0 offset
  tiff.add(b16(1)); // one entry
  tiff.add(b16(0x0112)); // tag: Orientation
  tiff.add(b16(3)); // type: SHORT
  tiff.add(b32(1)); // count: 1
  // SHORT value lives in the first 2 bytes of the 4-byte value/offset slot.
  tiff.add(bigEndian ? [(u16(orientation) >> 8) & 0xFF, u16(orientation) & 0xFF, 0, 0]
                     : [u16(orientation) & 0xFF, (u16(orientation) >> 8) & 0xFF, 0, 0]);
  tiff.add(b32(0)); // next IFD offset

  final exif = BytesBuilder();
  exif.add([0x45, 0x78, 0x69, 0x66, 0x00, 0x00]); // 'Exif\0\0'
  exif.add(tiff.toBytes());
  final exifBytes = exif.toBytes();

  final segLen = exifBytes.length + 2;
  final segment = BytesBuilder();
  segment.add([0xFF, 0xE1, (segLen >> 8) & 0xFF, segLen & 0xFF]);
  segment.add(exifBytes);
  return segment.toBytes();
}

Uint8List _jpegWithExif() {
  // Minimal SOI + APP1 (EXIF) + SOF + EOI
  final buf = BytesBuilder();
  buf.add([0xFF, 0xD8]); // SOI
  // APP1 EXIF segment: marker (2) + length (2) + 'Exif\0\0' (6) + data
  final exifData = Uint8List(60);
  exifData[0] = 0x45; // E
  exifData[1] = 0x78; // x
  exifData[2] = 0x69; // i
  exifData[3] = 0x66; // f
  exifData[4] = 0x00;
  exifData[5] = 0x00;
  final segLen = exifData.length + 2;
  buf.add([0xFF, 0xE1]); // APP1 marker
  buf.add([(segLen >> 8) & 0xFF, segLen & 0xFF]);
  buf.add(exifData);
  buf.add([0xFF, 0xD9]); // EOI
  return buf.toBytes();
}

Uint8List _jpegWithoutExif() {
  return Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]);
}
