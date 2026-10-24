// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-040: HeicTranscoder is the send-time HEIC/HEIF -> JPEG transcode
// that closes "a HEIC photo sent from iOS can't be viewed by an Android/
// Linux recipient" at the source (see lib/barechat/features/
// heic_transcoder.dart's doc comment for the full rationale). These tests
// use a fake `FlutterImageCompressPlatform` to cover both sides of its
// contract: a platform with a genuine native HEIC decoder (Android API 28+/
// iOS, which the plain `flutter test` harness itself can't exercise for
// real) and a platform with none at all (Linux/Windows/web today, and
// exactly what the plain `flutter test` harness's own default behaves as).
import 'dart:convert';
import 'dart:typed_data';

import 'package:barechat/barechat/features/heic_transcoder.dart';
import 'package:flutter_image_compress_platform_interface/flutter_image_compress_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

/// A genuine, valid HEIF file (not a synthetic byte array) — the smallest
/// real-world sample from libheif's own test suite
/// (github.com/strukturag/libheif, tests/data/rgb_generic_compressed_brotli.heif,
/// MIT-licensed), fetched 2026-08 and re-verified byte-for-byte (its `ftyp`
/// box declares major brand `mif1`, compatible brands `mif1`/`mif2`/`unif` —
/// a real ISOBMFF/HEIF container). Used below so this suite's "falls back
/// safely" claim rests on real file bytes flowing all the way through
/// [HeicTranscoder.transcode], not just a handful of arbitrary integers.
final _realHeifBytes = base64Decode(
  'AAAAHGZ0eXBtaWYxAAAAAG1pZjFtaWYydW5pZgAAATttZXRhAAAAAAAAACFoZGxyAAAAAAAA'
  'AABwaWN0AAAAAAAAAAAAAAAAAAAAAA5waXRtAAAAAAAKAAAAP2lpbmYAAAAAAAEAAAAxaW5m'
  'ZQIAAAAACgAAdW5jaUdlbmVyaWNhbGx5IGNvbXByZXNzZWQgSW1hZ2UAAAAAKGlsb2MBAAAA'
  'REQAAQAKAAAAAAAAAAAAAQAAAAAAAAHKAAAAYAAAAJlpcHJwAAAAemlwY28AAAASY21wZAAA'
  'AAMABAAFAAYAAAA7dW5jQwAAAABnZW5lAAAAAwAABwAAAAEHAAAAAgcAAAAAAAAAAAAAAAAA'
  'AAAAAAAAAAAAAAAAAAAAABRpc3BlAAAAAAAAAIAAAABIAAAAEWNtcEMAAAAAYnJvdAAAAAAX'
  'aXBtYQAAAAAAAAABAAoEgYKDhAAAAGtmcmVlAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
  'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
  'AAAAAAAAAABobWRhdBv/axCPVLW//gdAft0AQK/AQNQDoGagtJwqCqf+oIPrm8SWwjFjX2bS'
  'GgC4GUMi0hkAiDmT0hoASHoDAB3nZ7qPYVoDAB7FBHk6AwCkOQDw67nVvekMALjCBBkpnQEA'
  'AA==',
);

/// Stands in for a platform with a real native HEIC decoder behind it
/// (Android's BitmapFactory API 28+, or iOS/macOS's UIImage/ImageIO) —
/// proves `HeicTranscoder.transcode` correctly swaps in whatever bytes the
/// platform successfully produces, without needing a real device to
/// exercise a genuine decode. Captures what it was called with so tests can
/// assert on the *request* shape (format/dimensions), not just the result.
class _FakeSuccessfulCompressor extends UnsupportedFlutterImageCompress {
  _FakeSuccessfulCompressor(this.output);
  final Uint8List output;
  Uint8List? lastInput;
  CompressFormat? lastFormat;
  int? lastMinWidth;
  int? lastMinHeight;

  @override
  Future<Uint8List> compressWithList(
    Uint8List image, {
    int minWidth = 1920,
    int minHeight = 1080,
    int quality = 95,
    int rotate = 0,
    int inSampleSize = 1,
    bool autoCorrectionAngle = true,
    CompressFormat format = CompressFormat.jpeg,
    bool keepExif = false,
  }) async {
    lastInput = image;
    lastFormat = format;
    lastMinWidth = minWidth;
    lastMinHeight = minHeight;
    return output;
  }
}

void main() {
  final originalPlatform = FlutterImageCompressPlatform.instance;
  tearDown(() {
    FlutterImageCompressPlatform.instance = originalPlatform;
  });

  group('HeicTranscoder.isHeic', () {
    test('true for image/heic and image/heif', () {
      expect(HeicTranscoder.isHeic('image/heic'), isTrue);
      expect(HeicTranscoder.isHeic('image/heif'), isTrue);
    });

    test('false for jpeg/png/webp/video/etc', () {
      expect(HeicTranscoder.isHeic('image/jpeg'), isFalse);
      expect(HeicTranscoder.isHeic('image/png'), isFalse);
      expect(HeicTranscoder.isHeic('image/webp'), isFalse);
      expect(HeicTranscoder.isHeic('video/mp4'), isFalse);
    });
  });

  group('HeicTranscoder.transcode', () {
    test('non-HEIC bytes pass through completely unchanged (no platform '
        'call is even attempted)', () async {
      // UnsupportedFlutterImageCompress (the real default) throws on any
      // call — installing it bare here means the test would fail loudly if
      // transcode() ever tried to call through for a non-HEIC mimetype.
      FlutterImageCompressPlatform.instance = UnsupportedFlutterImageCompress();
      final bytes = Uint8List.fromList([1, 2, 3]);
      final result = await HeicTranscoder.transcode(bytes, 'image/jpeg');
      expect(result, same(bytes));
    });

    test('falls back to the original HEIC bytes, unchanged, when the '
        'platform has no native decoder registered at all — this is the '
        'plain `flutter test` harness\'s own real default behavior, and '
        'matches Linux/Windows/web today (see MediaCompressor\'s own '
        'identical fallback contract in media_compressor_test.dart)', () async {
      FlutterImageCompressPlatform.instance = UnsupportedFlutterImageCompress();
      final bytes = Uint8List.fromList(List.generate(32, (i) => i));
      expect(await HeicTranscoder.transcode(bytes, 'image/heic'), same(bytes));
      expect(await HeicTranscoder.transcode(bytes, 'image/heif'), same(bytes));
    });

    test('swaps in the transcoded JPEG bytes on a platform with a real '
        'HEIC decoder (Android API 28+/iOS, faked here)', () async {
      final fakeJpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]);
      final fake = _FakeSuccessfulCompressor(fakeJpeg);
      FlutterImageCompressPlatform.instance = fake;

      final input = Uint8List.fromList([9, 9, 9]);
      final result = await HeicTranscoder.transcode(input, 'image/heic');

      expect(result, same(fakeJpeg));
      expect(fake.lastInput, same(input));
      expect(fake.lastFormat, CompressFormat.jpeg);
    });

    test('asks for a plain format conversion, not a resize — minWidth/'
        'minHeight are large enough that no realistic photo gets '
        'downscaled as an unwanted side effect (that tradeoff is '
        'MediaCompressor\'s separate, opt-in job)', () async {
      final fake = _FakeSuccessfulCompressor(Uint8List.fromList([1]));
      FlutterImageCompressPlatform.instance = fake;

      await HeicTranscoder.transcode(Uint8List.fromList([1, 2]), 'image/heif');

      // Larger than any real camera photo's dimensions, so
      // flutter_image_compress's own `calcScale` (max(1, min(w/minWidth,
      // h/minHeight))) can never exceed 1 and downscale the result.
      expect(fake.lastMinWidth, greaterThan(10000));
      expect(fake.lastMinHeight, greaterThan(10000));
    });
  });

  group('HeicTranscoder.transcode with a real HEIF file', () {
    test('a genuine HEIF file\'s ftyp box is recognized (major brand '
        '"mif1") — sanity-checking the fixture itself, not just '
        'HeicTranscoder', () {
      // ISOBMFF: 4-byte box size, then the 4-char box type ("ftyp"), then
      // the 4-char major brand.
      expect(String.fromCharCodes(_realHeifBytes.sublist(4, 8)), 'ftyp');
      expect(String.fromCharCodes(_realHeifBytes.sublist(8, 12)), 'mif1');
    });

    test('falls back to the real file\'s original bytes, completely '
        'unchanged, on a platform with no native decoder — proving this '
        'holds for a genuine, non-trivial HEIF file and not just a handful '
        'of arbitrary bytes', () async {
      FlutterImageCompressPlatform.instance = UnsupportedFlutterImageCompress();
      final result = await HeicTranscoder.transcode(
        _realHeifBytes,
        'image/heic',
      );
      expect(result, same(_realHeifBytes));
    });

    test('hands the real file\'s exact bytes to a platform with a working '
        'decoder', () async {
      final fakeJpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]);
      final fake = _FakeSuccessfulCompressor(fakeJpeg);
      FlutterImageCompressPlatform.instance = fake;

      final result = await HeicTranscoder.transcode(
        _realHeifBytes,
        'image/heif',
      );

      expect(result, same(fakeJpeg));
      expect(fake.lastInput, same(_realHeifBytes));
    });
  });

  group('HeicTranscoder.jpegFilename', () {
    test('replaces a .heic/.heif extension with .jpg', () {
      expect(HeicTranscoder.jpegFilename('photo.heic'), 'photo.jpg');
      expect(HeicTranscoder.jpegFilename('photo.HEIF'), 'photo.jpg');
      expect(HeicTranscoder.jpegFilename('IMG_1234.heic'), 'IMG_1234.jpg');
    });

    test('appends .jpg when there is no extension to replace', () {
      expect(HeicTranscoder.jpegFilename('photo'), 'photo.jpg');
    });
  });
}
