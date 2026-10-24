// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:typed_data';

import 'package:barechat/barechat/features/exif_stripper.dart';
import 'package:flutter_test/flutter_test.dart';
// A real, independent JPEG/EXIF codec (not written by this project) used
// only by the REQ-MEDIA-050 group below: it builds the GPS-tagged fixture
// and re-decodes both the fixture and ExifStripper's own output, so the
// GPS-tags-genuinely-present and pixels-still-intact assertions are never
// just ExifStripper checking its own homework with its own byte-walker.
import 'package:image/image.dart' as img;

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
      expect(
        ExifStripper.readOrientation(
          Uint8List.fromList([0x89, 0x50, 0x4E, 0x47]),
        ),
        1,
      );
    });

    test('returns 1 when the APP1 segment has no real Exif/TIFF payload', () {
      expect(ExifStripper.readOrientation(_jpegWithExif()), 1);
    });

    for (final orientation in [1, 2, 3, 4, 5, 6, 7, 8]) {
      test(
        'reads orientation $orientation from a little-endian (Intel) TIFF header',
        () {
          final jpeg = _jpegWithOrientation(orientation, bigEndian: false);
          expect(ExifStripper.readOrientation(jpeg), orientation);
        },
      );

      test(
        'reads orientation $orientation from a big-endian (Motorola) TIFF header',
        () {
          final jpeg = _jpegWithOrientation(orientation, bigEndian: true);
          expect(ExifStripper.readOrientation(jpeg), orientation);
        },
      );
    }

    test('is unaffected by an unrelated APP0/JFIF segment before APP1', () {
      final buf = BytesBuilder();
      buf.add([0xFF, 0xD8]); // SOI
      // APP0/JFIF segment, deliberately not APP1, to make sure the walker
      // correctly skips over it via its length field on the way to APP1.
      final jfif = Uint8List.fromList([
        0x4A,
        0x46,
        0x49,
        0x46,
        0x00,
        1,
        2,
        0,
        0,
        0,
        0,
        0,
        0,
      ]);
      final jfifLen = jfif.length + 2;
      buf.add([0xFF, 0xE0, (jfifLen >> 8) & 0xFF, jfifLen & 0xFF]);
      buf.add(jfif);
      buf.add(_exifSegmentBytes(6, bigEndian: false));
      buf.add([0xFF, 0xD9]);
      expect(ExifStripper.readOrientation(buf.toBytes()), 6);
    });
  });

  // covers: REQ-MEDIA-050
  //
  // The trap this group exists to avoid: a test that runs strip() on an
  // image with NO GPS data and asserts there is no GPS data afterwards
  // passes trivially and proves nothing. Every test below starts from a
  // JPEG that genuinely carries a real EXIF GPS IFD (GPSLatitudeRef/
  // GPSLatitude/GPSLongitudeRef/GPSLongitude, plus the GPSInfoIFDPointer a
  // real camera/phone writes into IFD0 to point at it) built via the
  // `image` package's own encoder — not hand-rolled all-zero bytes like
  // `_jpegWithExif()` above — and every assertion is checked in the order
  // that makes the test fail instead of degenerating into REQ-MEDIA-027's
  // old vacuous shape:
  //   1. the fixture really has GPS tags, decoded independently of
  //      ExifStripper (so a broken fixture fails THIS test, not silently
  //      passes it);
  //   2. strip() removes them;
  //   3. the stripped file is still a valid, decodable JPEG with every
  //      pixel identical to the original (a stripper that corrupts the
  //      file would also make the GPS tags disappear, and a weaker test
  //      that only checked step 2 would pass it by mistake).
  group('ExifStripper.strip (REQ-MEDIA-050): real GPS-tagged photo', () {
    test(
      'genuinely strips a real GPS IFD and leaves image pixels intact',
      () async {
        final original = _jpegWithRealGps();

        // (1) Precondition: the fixture must really carry GPS tags, verified
        // via `image`'s own independent EXIF decoder. If the fixture builder
        // below were ever broken (e.g. someone "simplified" it to stop
        // writing the GPS sub-IFD), every assertion in this block fails —
        // there is no code path from an untagged fixture to a green test.
        final beforeExif = img.decodeJpgExif(original);
        expect(
          beforeExif,
          isNotNull,
          reason: 'fixture must carry an APP1/Exif segment at all',
        );
        expect(
          beforeExif!.gpsIfd.isEmpty,
          isFalse,
          reason: 'fixture must carry a real GPS sub-IFD',
        );
        for (final tagName in [
          'GPSLatitudeRef',
          'GPSLatitude',
          'GPSLongitudeRef',
          'GPSLongitude',
        ]) {
          expect(
            beforeExif.gpsIfd.containsKey(img.exifTagNameToID[tagName]!),
            isTrue,
            reason: 'fixture must carry a real $tagName tag',
          );
        }
        expect(
          (beforeExif.gpsIfd[img.exifTagNameToID['GPSLatitudeRef']!]
                  as img.IfdValueAscii)
              .value,
          'N',
        );
        expect(
          (beforeExif.gpsIfd[img.exifTagNameToID['GPSLongitudeRef']!]
                  as img.IfdValueAscii)
              .value,
          'W',
        );
        final latDeg = beforeExif.gpsIfd[img.exifTagNameToID['GPSLatitude']!]!
            .toDouble(0);
        expect(latDeg, 37); // degrees component of 37°48'22.11"N

        // Also confirm via the *original* image decode (not just the raw
        // EXIF reader) that this is a real, valid, decodable photo before
        // we touch it at all.
        final beforeImage = img.decodeJpg(original);
        expect(beforeImage, isNotNull);

        // (2) strip() actually removes the GPS/location data.
        final stripped = await ExifStripper.strip(original);
        expect(stripped, isNotNull);
        final afterExif = img.decodeJpgExif(stripped!);
        expect(
          afterExif,
          isNull,
          reason: 'the whole APP1/Exif segment — GPS included — must be gone',
        );

        // (3) The stripped file is still a valid, decodable JPEG, and its
        // pixels are bit-for-bit identical to the original — a stripper
        // that corrupted the scan data would also make the GPS tags
        // disappear (by mangling the file past what any decoder accepts),
        // and would wrongly pass a test that only checked step 2.
        final afterImage = img.decodeJpg(stripped);
        expect(
          afterImage,
          isNotNull,
          reason: 'stripped file must still be a valid, decodable JPEG',
        );
        expect(afterImage!.width, beforeImage!.width);
        expect(afterImage.height, beforeImage.height);
        for (var y = 0; y < beforeImage.height; y++) {
          for (var x = 0; x < beforeImage.width; x++) {
            final before = beforeImage.getPixel(x, y);
            final after = afterImage.getPixel(x, y);
            expect(
              after.r,
              before.r,
              reason: 'pixel ($x,$y) red channel changed after stripping',
            );
            expect(
              after.g,
              before.g,
              reason: 'pixel ($x,$y) green channel changed after stripping',
            );
            expect(
              after.b,
              before.b,
              reason: 'pixel ($x,$y) blue channel changed after stripping',
            );
          }
        }
      },
    );

    test(
      'sanity check: a fixture built with no GPS data fails the presence assertion',
      () {
        // Not part of the app's own test suite contract — this exists only
        // to demonstrate, in-repo, that the precondition check above is not
        // vacuous: an untagged fixture is provably rejected by it.
        final untagged = img.encodeJpg(img.Image(width: 2, height: 2));
        final exif = img.decodeJpgExif(untagged);
        final hasGps = exif != null && !exif.gpsIfd.isEmpty;
        expect(hasGps, isFalse);
      },
    );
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
  List<int> b16(int v) =>
      bigEndian ? [(v >> 8) & 0xFF, v & 0xFF] : [v & 0xFF, (v >> 8) & 0xFF];
  List<int> b32(int v) => bigEndian
      ? [(v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF]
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
  tiff.add(
    bigEndian
        ? [(u16(orientation) >> 8) & 0xFF, u16(orientation) & 0xFF, 0, 0]
        : [u16(orientation) & 0xFF, (u16(orientation) >> 8) & 0xFF, 0, 0],
  );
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

/// A real, encoder-produced (not hand-rolled) small JPEG carrying a real
/// EXIF GPS IFD: 37°48'22.11"N 122°25'9.98"W, plus a distinct, non-uniform
/// per-pixel pattern so any corruption of the pixel data would change what
/// the pixel-intact assertions above see.
Uint8List _jpegWithRealGps() {
  final image = img.Image(width: 6, height: 6);
  for (var y = 0; y < image.height; y++) {
    for (var x = 0; x < image.width; x++) {
      image.setPixelRgb(
        x,
        y,
        (x * 37) % 256,
        (y * 53) % 256,
        ((x + y) * 29) % 256,
      );
    }
  }

  // Building the multi-rational (degrees, minutes, seconds) GPSLatitude/
  // GPSLongitude values without importing image's un-exported `Rational`
  // class by name: IfdValueRational(num, den) already builds a one-element
  // `List<Rational>` internally, so `.value.first` hands back a real
  // Rational instance to assemble the 3-element DMS list `.list()` wants.
  img.IfdValueRational dms(int deg, int min, int secNum, int secDen) =>
      img.IfdValueRational.list([
        img.IfdValueRational(deg, 1).value.first,
        img.IfdValueRational(min, 1).value.first,
        img.IfdValueRational(secNum, secDen).value.first,
      ]);

  final gps = image.exif.gpsIfd;
  gps[img.exifTagNameToID['GPSLatitudeRef']!] = img.IfdValueAscii('N');
  gps[img.exifTagNameToID['GPSLatitude']!] = dms(37, 48, 2211, 100);
  gps[img.exifTagNameToID['GPSLongitudeRef']!] = img.IfdValueAscii('W');
  gps[img.exifTagNameToID['GPSLongitude']!] = dms(122, 25, 998, 100);

  return img.encodeJpg(image, quality: 100);
}
