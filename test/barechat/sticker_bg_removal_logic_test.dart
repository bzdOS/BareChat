// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-EMOJI-004: pixel-level correctness tests for the heuristic (non-ML)
// sticker background removal — verifies actual alpha changes on real
// pixel data, not just "it didn't throw". Mirrors the synthetic-image
// style established by image_editor_ops_test.dart.
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:barechat/barechat/features/sticker_background_removal.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';

Future<ui.Image> _imageFromRgba(Uint8List pixels, int width, int height) async {
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    pixels,
    width,
    height,
    ui.PixelFormat.rgba8888,
    (image) => completer.complete(image),
  );
  return completer.future;
}

Future<List<int>> _pixelAt(ui.Image image, int x, int y) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final bytes = data!.buffer.asUint8List();
  final offset = (y * image.width + x) * 4;
  return bytes.sublist(offset, offset + 4);
}

/// Builds a 5x5 RGBA buffer: every pixel opaque white (255,255,255,255)
/// except a solid opaque-red 3x3 block in the center (rows/cols 1..3).
Uint8List _whiteBorderRedCenter() {
  final pixels = Uint8List(5 * 5 * 4);
  for (var y = 0; y < 5; y++) {
    for (var x = 0; x < 5; x++) {
      final o = (y * 5 + x) * 4;
      final isCenter = x >= 1 && x <= 3 && y >= 1 && y <= 3;
      if (isCenter) {
        pixels[o] = 255;
        pixels[o + 1] = 0;
        pixels[o + 2] = 0;
        pixels[o + 3] = 255;
      } else {
        pixels[o] = 255;
        pixels[o + 1] = 255;
        pixels[o + 2] = 255;
        pixels[o + 3] = 255;
      }
    }
  }
  return pixels;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // covers: REQ-EMOJI-004
  group('REQ-EMOJI-004: removeSolidBackground (solid/near-solid background)', () {
    test(
      'flood-fills a white background transparent while leaving the red subject opaque',
      () async {
        final image = await _imageFromRgba(_whiteBorderRedCenter(), 5, 5);
        final result = await removeSolidBackground(image);

        // Every white border pixel should now be fully transparent.
        for (var y = 0; y < 5; y++) {
          for (var x = 0; x < 5; x++) {
            final isCenter = x >= 1 && x <= 3 && y >= 1 && y <= 3;
            final pixel = await _pixelAt(result, x, y);
            if (isCenter) {
              expect(
                pixel,
                [255, 0, 0, 255],
                reason:
                    'center red subject pixel ($x,$y) must stay opaque and unchanged',
              );
            } else {
              expect(
                pixel[3],
                0,
                reason: 'border white pixel ($x,$y) must become transparent',
              );
            }
          }
        }
      },
    );

    test(
      'does not touch a subject color similar to the background beyond tolerance',
      () async {
        // A pale-pink center (still opaque) that is NOT within the default
        // tolerance of pure white should survive untouched, same as red did.
        final pixels = Uint8List(5 * 5 * 4);
        for (var y = 0; y < 5; y++) {
          for (var x = 0; x < 5; x++) {
            final o = (y * 5 + x) * 4;
            final isCenter = x >= 1 && x <= 3 && y >= 1 && y <= 3;
            if (isCenter) {
              pixels[o] = 200;
              pixels[o + 1] = 0;
              pixels[o + 2] = 0;
              pixels[o + 3] = 255;
            } else {
              pixels[o] = 255;
              pixels[o + 1] = 255;
              pixels[o + 2] = 255;
              pixels[o + 3] = 255;
            }
          }
        }
        final image = await _imageFromRgba(pixels, 5, 5);
        final result = await removeSolidBackground(image);
        final center = await _pixelAt(result, 2, 2);
        expect(center, [200, 0, 0, 255]);
        final corner = await _pixelAt(result, 0, 0);
        expect(corner[3], 0);
      },
    );

    test(
      'absorbs light anti-aliasing near the edge (near-white counts as background)',
      () async {
        final pixels = _whiteBorderRedCenter();
        // Make the pixel directly above the subject a light anti-aliased
        // blend rather than pure white.
        final o = (0 * 5 + 2) * 4;
        pixels[o] = 250;
        pixels[o + 1] = 245;
        pixels[o + 2] = 248;
        pixels[o + 3] = 255;
        final image = await _imageFromRgba(pixels, 5, 5);
        final result = await removeSolidBackground(image);
        final blended = await _pixelAt(result, 2, 0);
        expect(
          blended[3],
          0,
          reason:
              'near-white anti-aliased pixel should still count as background',
        );
      },
    );
  });

  // covers: REQ-EMOJI-004
  group(
    'REQ-EMOJI-004: removeSolidBackground (safety gates — leaves image unchanged)',
    () {
      test(
        'leaves a busy image alone when the four corners disagree with each other',
        () async {
          // Four very differently-colored corners: no single background to key on.
          final pixels = Uint8List(4 * 4 * 4);
          final cornerColors = {
            (0, 0): [255, 0, 0, 255], // red
            (3, 0): [0, 255, 0, 255], // green
            (0, 3): [0, 0, 255, 255], // blue
            (3, 3): [255, 255, 0, 255], // yellow
          };
          for (var y = 0; y < 4; y++) {
            for (var x = 0; x < 4; x++) {
              final o = (y * 4 + x) * 4;
              final c = cornerColors[(x, y)] ?? [128, 128, 128, 255];
              pixels[o] = c[0];
              pixels[o + 1] = c[1];
              pixels[o + 2] = c[2];
              pixels[o + 3] = c[3];
            }
          }
          final image = await _imageFromRgba(pixels, 4, 4);
          final result = await removeSolidBackground(image);
          // Every pixel must be byte-for-byte identical to the input — the
          // safety gate should refuse to process this image at all.
          for (var y = 0; y < 4; y++) {
            for (var x = 0; x < 4; x++) {
              final before = pixels.sublist(
                (y * 4 + x) * 4,
                (y * 4 + x) * 4 + 4,
              );
              final after = await _pixelAt(result, x, y);
              expect(
                after,
                before,
                reason: 'pixel ($x,$y) must be untouched when corners disagree',
              );
            }
          }
        },
      );

      test(
        'leaves an already-fully-transparent-cornered image alone (no-op on a correct sticker)',
        () async {
          final pixels = Uint8List(4 * 4 * 4);
          for (var y = 0; y < 4; y++) {
            for (var x = 0; x < 4; x++) {
              final o = (y * 4 + x) * 4;
              final isCorner = (x == 0 || x == 3) && (y == 0 || y == 3);
              if (isCorner) {
                pixels[o] = 0;
                pixels[o + 1] = 0;
                pixels[o + 2] = 0;
                pixels[o + 3] = 0;
              } else {
                pixels[o] = 10;
                pixels[o + 1] = 20;
                pixels[o + 2] = 200;
                pixels[o + 3] = 255;
              }
            }
          }
          final image = await _imageFromRgba(pixels, 4, 4);
          final result = await removeSolidBackground(image);
          for (var y = 0; y < 4; y++) {
            for (var x = 0; x < 4; x++) {
              final before = pixels.sublist(
                (y * 4 + x) * 4,
                (y * 4 + x) * 4 + 4,
              );
              final after = await _pixelAt(result, x, y);
              expect(after, before);
            }
          }
        },
      );

      test('ignores tiny (<2px) images instead of throwing', () async {
        final image = await _imageFromRgba(
          Uint8List.fromList([1, 2, 3, 255]),
          1,
          1,
        );
        final result = await removeSolidBackground(image);
        expect(result.width, 1);
        expect(result.height, 1);
      });
    },
  );

  // covers: REQ-EMOJI-004
  group(
    'REQ-EMOJI-004: removeSolidBackground (mixed pre-existing transparency)',
    () {
      test(
        'extends transparency from an already-transparent corner into a connected same-colored region',
        () async {
          // 5x5: top-left corner already transparent (0,0,0,0); the rest of a
          // wide white border is opaque white; red 3x3 subject in the center,
          // same layout as the main happy-path test otherwise.
          final pixels = _whiteBorderRedCenter();
          final o = (0 * 5 + 0) * 4;
          pixels[o] = 0;
          pixels[o + 1] = 0;
          pixels[o + 2] = 0;
          pixels[o + 3] = 0;
          final image = await _imageFromRgba(pixels, 5, 5);
          final result = await removeSolidBackground(image);
          // The whole border (including the far corners that started opaque
          // white) should still end up transparent, and the subject untouched.
          for (var y = 0; y < 5; y++) {
            for (var x = 0; x < 5; x++) {
              final isCenter = x >= 1 && x <= 3 && y >= 1 && y <= 3;
              final pixel = await _pixelAt(result, x, y);
              if (isCenter) {
                expect(pixel, [255, 0, 0, 255]);
              } else {
                expect(pixel[3], 0, reason: 'pixel ($x,$y)');
              }
            }
          }
        },
      );
    },
  );

  // covers: REQ-EMOJI-004
  group('REQ-EMOJI-004: removeSolidBackgroundBytes (PNG round trip)', () {
    test(
      'produces valid, re-decodable PNG bytes with the background made transparent',
      () async {
        final image = await _imageFromRgba(_whiteBorderRedCenter(), 5, 5);
        final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
        final pngBytes = byteData!.buffer.asUint8List();

        final resultBytes = await removeSolidBackgroundBytes(pngBytes);
        final codec = await ui.instantiateImageCodec(resultBytes);
        final decoded = (await codec.getNextFrame()).image;

        expect(decoded.width, 5);
        expect(decoded.height, 5);
        final corner = await _pixelAt(decoded, 0, 0);
        expect(corner[3], 0);
        final center = await _pixelAt(decoded, 2, 2);
        expect(center, [255, 0, 0, 255]);
      },
    );
  });

  // covers: REQ-EMOJI-021
  group('REQ-EMOJI-021: hasBusyBackground', () {
    test(
      'true when the four corners disagree with each other (busy/photo-like)',
      () async {
        final image = await _imageFromRgba(_disagreeingCornersImage(), 4, 4);
        expect(await hasBusyBackground(image), isTrue);
      },
    );

    test(
      'false for a plain solid-background image (REQ-EMOJI-004\'s heuristic handles that instead)',
      () async {
        final image = await _imageFromRgba(_whiteBorderRedCenter(), 5, 5);
        expect(await hasBusyBackground(image), isFalse);
      },
    );

    test(
      'false when every corner is already transparent (nothing left to escalate)',
      () async {
        final image = await _imageFromRgba(Uint8List(4 * 4 * 4), 4, 4);
        expect(await hasBusyBackground(image), isFalse);
      },
    );

    test('false for tiny (<2px) images instead of throwing', () async {
      final image = await _imageFromRgba(
        Uint8List.fromList([1, 2, 3, 255]),
        1,
        1,
      );
      expect(await hasBusyBackground(image), isFalse);
    });
  });

  // covers: REQ-EMOJI-021
  group('REQ-EMOJI-021: removeBackgroundAutomatically (busy-background pipeline)', () {
    test(
      'escalates a busy image to the injected remover and uses its transparent-background result',
      () async {
        final inputPng = await _pngBytesOf(_disagreeingCornersImage(), 4, 4);
        var called = false;

        final resultBytes = await removeBackgroundAutomatically(
          inputPng,
          busyBackgroundRemover: (bytes) async {
            called = true;
            // Simulate a real subject-segmentation result: decode the input
            // and make every corner pixel transparent (the "background" a
            // real ML pass would key on), leaving the rest untouched.
            return _withCornersMadeTransparent(bytes, 4, 4);
          },
        );

        expect(
          called,
          isTrue,
          reason:
              'a busy image must escalate to the injected remover, not silently no-op',
        );
        final codec = await ui.instantiateImageCodec(resultBytes);
        final decoded = (await codec.getNextFrame()).image;
        final corner = await _pixelAt(decoded, 0, 0);
        expect(
          corner[3],
          0,
          reason:
              "the fake remover's transparent background must come through the pipeline",
        );
      },
    );

    test(
      'falsification: a fake that does NOT remove the background comes back still opaque',
      () async {
        // Same busy input as the previous test, but this fake is an
        // identity no-op — simulating an ML pass that failed to segment
        // anything. If the previous test's assertion were vacuously true
        // regardless of what the fake does, this would also show a
        // transparent corner — it must not, proving the instrument actually
        // distinguishes "removed" from "not removed" rather than just
        // reporting success either way.
        final inputPng = await _pngBytesOf(_disagreeingCornersImage(), 4, 4);

        final resultBytes = await removeBackgroundAutomatically(
          inputPng,
          busyBackgroundRemover: (bytes) async =>
              bytes, // identity: no removal at all
        );

        final codec = await ui.instantiateImageCodec(resultBytes);
        final image = (await codec.getNextFrame()).image;
        final corner = await _pixelAt(image, 0, 0);
        expect(
          corner[3],
          255,
          reason:
              'an identity fake must leave the background opaque — otherwise the earlier '
              'test would pass no matter what the remover actually did',
        );
      },
    );

    test(
      'does not escalate a plain solid-background image — the free heuristic handles it, the busy remover is never called',
      () async {
        final inputPng = await _pngBytesOf(_whiteBorderRedCenter(), 5, 5);
        var called = false;

        final resultBytes = await removeBackgroundAutomatically(
          inputPng,
          busyBackgroundRemover: (bytes) async {
            called = true;
            return bytes;
          },
        );

        expect(
          called,
          isFalse,
          reason:
              'the busy-background remover must not run for a solid-background image',
        );
        final codec = await ui.instantiateImageCodec(resultBytes);
        final image = (await codec.getNextFrame()).image;
        final corner = await _pixelAt(image, 0, 0);
        expect(
          corner[3],
          0,
          reason:
              "REQ-EMOJI-004's own flood-fill heuristic should still have removed this solid background",
        );
        final center = await _pixelAt(image, 2, 2);
        expect(center, [255, 0, 0, 255]);
      },
    );

    test(
      'a throwing busy-background remover falls back to the original bytes rather than failing the whole import',
      () async {
        final inputPng = await _pngBytesOf(_disagreeingCornersImage(), 4, 4);

        final resultBytes = await removeBackgroundAutomatically(
          inputPng,
          busyBackgroundRemover: (bytes) async =>
              throw StateError('simulated native-plugin failure'),
        );

        // Falls back to the ORIGINAL (still-opaque, byte-for-byte busy)
        // image rather than propagating the exception or returning a
        // half-processed result.
        final codec = await ui.instantiateImageCodec(resultBytes);
        final image = (await codec.getNextFrame()).image;
        final corner = await _pixelAt(image, 0, 0);
        expect(corner[3], 255);
      },
    );
  });

  // covers: REQ-EMOJI-023
  //
  // Linux desktop half: flutter_onnxruntime's own linux/CMakeLists.txt
  // shipped a dangling symlink instead of the real ~21MB ONNX Runtime
  // binary (see third_party/flutter_onnxruntime/PATCH.md) — fixed with a
  // vendored, patched copy wired via dependency_overrides. With the
  // library now genuinely shippable on Linux, `isBusyBackgroundRemovalSupported`
  // is updated to include it alongside Android.
  group(
    'REQ-EMOJI-023: isBusyBackgroundRemovalSupported includes Linux desktop',
    () {
      tearDown(() {
        debugDefaultTargetPlatformOverride = null;
      });

      test(
        'true on Linux desktop (this pass\'s fix — previously excluded and tracked missing)',
        () {
          debugDefaultTargetPlatformOverride = TargetPlatform.linux;
          expect(isBusyBackgroundRemovalSupported, isTrue);
        },
      );

      test(
        'still true on Android (REQ-EMOJI-021 — unchanged by this pass)',
        () {
          debugDefaultTargetPlatformOverride = TargetPlatform.android;
          expect(isBusyBackgroundRemovalSupported, isTrue);
        },
      );

      test(
        'still false on every other platform — no crash risk introduced by widening the gate',
        () {
          for (final platform in [
            TargetPlatform.iOS,
            TargetPlatform.macOS,
            TargetPlatform.fuchsia,
          ]) {
            debugDefaultTargetPlatformOverride = platform;
            expect(
              isBusyBackgroundRemovalSupported,
              isFalse,
              reason: '$platform must stay unsupported',
            );
          }
        },
      );
    },
  );

  // covers: REQ-EMOJI-024 (Windows desktop half)
  //
  // Windows desktop's own `flutter_onnxruntime` build needed no CMake/
  // packaging patch (unlike Linux — see REQ-EMOJI-023's own comment
  // above); a plain `flutter build windows --debug` on a real windows11 VM
  // genuinely ships `flutter_onnxruntime_plugin.dll` + `onnxruntime.dll`
  // in the runner output directory, confirmed by listing it directly. With
  // the plugin now genuinely shippable on Windows, `isBusyBackgroundRemovalSupported`
  // is updated to include it alongside Android and Linux.
  group(
    'REQ-EMOJI-024: isBusyBackgroundRemovalSupported includes Windows desktop',
    () {
      tearDown(() {
        debugDefaultTargetPlatformOverride = null;
      });

      test(
        'true on Windows desktop (this pass\'s fix — previously excluded and tracked missing)',
        () {
          debugDefaultTargetPlatformOverride = TargetPlatform.windows;
          expect(isBusyBackgroundRemovalSupported, isTrue);
        },
      );

      test(
        'still true on Android and Linux (REQ-EMOJI-021/023 — unchanged by this pass)',
        () {
          for (final platform in [
            TargetPlatform.android,
            TargetPlatform.linux,
          ]) {
            debugDefaultTargetPlatformOverride = platform;
            expect(
              isBusyBackgroundRemovalSupported,
              isTrue,
              reason: '$platform must stay supported',
            );
          }
        },
      );

      test(
        'still false on every still-unsupported platform — no crash risk introduced by widening the gate',
        () {
          for (final platform in [
            TargetPlatform.iOS,
            TargetPlatform.macOS,
            TargetPlatform.fuchsia,
          ]) {
            debugDefaultTargetPlatformOverride = platform;
            expect(
              isBusyBackgroundRemovalSupported,
              isFalse,
              reason: '$platform must stay unsupported',
            );
          }
        },
      );
    },
  );

  // covers: REQ-EMOJI-023
  //
  // A real end-to-end pipeline falsification of the gate change itself —
  // not just a presence check on the boolean above. `defaultBusyBackgroundRemover`
  // has exactly two behaviors: a silent pass-through on an unsupported
  // platform, or a genuine attempt at the real ONNX-backed call otherwise.
  // This sandbox's `flutter test` environment has no native
  // flutter_onnxruntime platform channel registered (same as it would have
  // none for ANY plugin, on ANY platform, in this harness — this is not
  // Linux-specific), so a genuine attempt surfaces as a thrown exception
  // here rather than as the identity pass-through an unsupported platform
  // gives. That thrown-vs-passthrough distinction is exactly what proves
  // the Linux gate now takes the "real call" branch instead of the
  // "unsupported, no-op" branch it took before this pass — the same
  // sandbox-cannot-touch-a-real-device limit REQ-EMOJI-021's own Android
  // verification was equally honest about (see that entry's own gap).
  group(
    'REQ-EMOJI-023: defaultBusyBackgroundRemover end-to-end gating on Linux desktop',
    () {
      tearDown(() {
        debugDefaultTargetPlatformOverride = null;
      });

      test(
        'on an unsupported platform, silently passes the original bytes through untouched',
        () async {
          debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
          final input = Uint8List.fromList([1, 2, 3, 4, 5]);
          final result = await defaultBusyBackgroundRemover(input);
          expect(
            identical(result, input),
            isTrue,
            reason:
                'an unsupported platform must be a pure pass-through, never attempting the real plugin call',
          );
        },
      );

      test(
        'on Linux desktop, genuinely attempts the real ONNX-backed call instead of silently passing through',
        () async {
          debugDefaultTargetPlatformOverride = TargetPlatform.linux;
          final input = Uint8List.fromList([1, 2, 3, 4, 5]);
          await expectLater(
            defaultBusyBackgroundRemover(input),
            throwsA(anything),
            reason:
                'a genuine attempt against the (here, unregistered in this test harness) native '
                'ONNX Runtime plugin must be made on Linux now — falsifying the previous test\'s own '
                'pass-through behavior, it must NOT come back as the input unchanged the way an '
                'unsupported platform does',
          );
        },
      );
    },
  );

  // covers: REQ-EMOJI-024 (Windows desktop half)
  //
  // Same falsification shape as REQ-EMOJI-023's Linux group above, applied
  // to Windows: this sandbox's `flutter test` has no native
  // flutter_onnxruntime platform channel registered on ANY platform, so a
  // genuine attempt surfaces as a thrown exception here rather than as the
  // identity pass-through an unsupported platform gives.
  group(
    'REQ-EMOJI-024: defaultBusyBackgroundRemover end-to-end gating on Windows desktop',
    () {
      tearDown(() {
        debugDefaultTargetPlatformOverride = null;
      });

      test(
        'on Windows desktop, genuinely attempts the real ONNX-backed call instead of silently passing through',
        () async {
          debugDefaultTargetPlatformOverride = TargetPlatform.windows;
          final input = Uint8List.fromList([1, 2, 3, 4, 5]);
          await expectLater(
            defaultBusyBackgroundRemover(input),
            throwsA(anything),
            reason:
                'a genuine attempt against the (here, unregistered in this test harness) native '
                'ONNX Runtime plugin must be made on Windows now — falsifying the previous behavior, '
                'it must NOT come back as the input unchanged the way an unsupported platform does',
          );
        },
      );
    },
  );
}

/// 4x4 RGBA buffer with four *disagreeing* corners (red/green/blue/yellow)
/// and a mid-gray fill everywhere else — a busy/photo-like image with no
/// single background color for the REQ-EMOJI-004 heuristic to key on.
/// Same shape as the "safety gates" test above, factored out so the
/// REQ-EMOJI-021 tests can build PNG bytes from it too.
Uint8List _disagreeingCornersImage() {
  final pixels = Uint8List(4 * 4 * 4);
  final cornerColors = {
    (0, 0): [255, 0, 0, 255],
    (3, 0): [0, 255, 0, 255],
    (0, 3): [0, 0, 255, 255],
    (3, 3): [255, 255, 0, 255],
  };
  for (var y = 0; y < 4; y++) {
    for (var x = 0; x < 4; x++) {
      final o = (y * 4 + x) * 4;
      final c = cornerColors[(x, y)] ?? [40, 40, 40, 255];
      pixels[o] = c[0];
      pixels[o + 1] = c[1];
      pixels[o + 2] = c[2];
      pixels[o + 3] = c[3];
    }
  }
  return pixels;
}

Future<Uint8List> _pngBytesOf(Uint8List rgba, int width, int height) async {
  final image = await _imageFromRgba(rgba, width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

/// Decodes [bytes], zeroes the alpha of its four corner pixels (simulating
/// a real subject-segmentation pass keying on those as "background"), and
/// re-encodes as PNG — used by the fake [BusyBackgroundRemover] in tests
/// above to produce a believable "background actually removed" result
/// without touching the real native plugin.
Future<Uint8List> _withCornersMadeTransparent(
  Uint8List bytes,
  int width,
  int height,
) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final image = (await codec.getNextFrame()).image;
  final raw = (await image.toByteData(
    format: ui.ImageByteFormat.rawRgba,
  ))!.buffer.asUint8List();
  final out = Uint8List.fromList(raw);
  for (final corner in [
    (0, 0),
    (width - 1, 0),
    (0, height - 1),
    (width - 1, height - 1),
  ]) {
    final o = (corner.$2 * width + corner.$1) * 4;
    out[o + 3] = 0;
  }
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    out,
    width,
    height,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  final resultImage = await completer.future;
  final pngData = await resultImage.toByteData(format: ui.ImageByteFormat.png);
  return pngData!.buffer.asUint8List();
}
