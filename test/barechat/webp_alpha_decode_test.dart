// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-EMOJI-006: independent, real pixel-level proof that this Flutter SDK's
// `.webp` decode (the same `dart:ui.instantiateImageCodec` path
// `Image.memory`/`Image.network` ultimately use) preserves alpha correctly
// instead of silently compositing a transparent region onto black or some
// other opaque background — the exact class of regression the requirement's
// own historical issues #1640/#1988/#2050/#2263/#2559 describe.
//
// Earlier passes over this requirement re-checked only the *app-code* level
// (no Container/decoration paints an opaque background behind a loaded
// image anywhere in encrypted_media.dart's `BCMediaImage` or
// message_bubble.dart's `_ImageContent`/`_customEmojiImageSpan`) but could
// not independently reproduce a real WebP-with-alpha decode, because
// constructing a valid WebP binary by hand was judged too error-prone to
// trust without a real encoder. Pillow (a real, standard WebP encoder,
// confirmed installed in this sandbox) closes that gap: the fixture below
// is genuine RIFF/WEBP container bytes, not a synthetic byte array.
//
// Fixture provenance (generated once, not at test time, so this suite has
// no Python/Pillow dependency at test-run time — same pattern
// heic_transcoder_test.dart uses for its own real HEIF fixture):
//   Pillow 12.2.0, lossless VP8L WebP, 8x8 RGBA: every pixel fully
//   transparent (0,0,0,0) except an opaque, pure-red 4x4 center block (rows/
//   cols 2..5) at (255,0,0,255) — the same white-border/red-center synthetic
//   style sticker_bg_removal_logic_test.dart already established for
//   REQ-EMOJI-004, adapted to a real encoded container instead of raw RGBA.
//   Before being trusted as ground truth here, the freshly-written file was
//   independently re-decoded by Pillow itself (a separate decode call from
//   the encode) and every one of its 64 pixels matched the intended values
//   exactly, confirming the lossless round-trip before this fixture was ever
//   handed to Flutter's own decoder.
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

/// A genuine, valid lossless WebP file (RIFF/WEBP/VP8L), 8x8 pixels: fully
/// transparent everywhere except an opaque pure-red 4x4 center block.
final Uint8List _realWebpWithAlpha = base64Decode(
  'UklGRh4AAABXRUJQVlA4TBIAAAAvB8ABEA8Q8x/zH4zhieh/8AA=',
);

const int _size = 8;

bool _isCenter(int x, int y) => x >= 2 && x <= 5 && y >= 2 && y <= 5;

List<int> _pixelAt(Uint8List rgba, int x, int y) {
  final offset = (y * _size + x) * 4;
  return rgba.sublist(offset, offset + 4);
}

void main() {
  // covers: REQ-EMOJI-006
  group('REQ-EMOJI-006: real WebP-with-alpha fixture sanity', () {
    test('the fixture itself is a genuine RIFF/WEBP container, not a '
        'synthetic byte array', () {
      // RIFF container: 4-byte magic, 4-byte little-endian size, "WEBP",
      // then the chunk fourCC. VP8L is Pillow's lossless chunk type.
      expect(String.fromCharCodes(_realWebpWithAlpha.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(_realWebpWithAlpha.sublist(8, 12)), 'WEBP');
      expect(String.fromCharCodes(_realWebpWithAlpha.sublist(12, 16)), 'VP8L');
    });
  });

  // covers: REQ-EMOJI-006
  group(
    'REQ-EMOJI-006: dart:ui.instantiateImageCodec preserves WebP alpha',
    () {
      testWidgets(
        'decoding a real transparent-border/opaque-red-center WebP through '
        "Flutter's actual decode path yields zero alpha in the transparent "
        'region and full-alpha pure red in the opaque region — not silently '
        'composited onto black or any other opaque background',
        (tester) async {
          // Real ui.Image decode does not resolve under the default fake-async
          // test zone testWidgets() runs in; runAsync() escapes to the real
          // event loop for it (same pattern image_editor_test.dart uses).
          await tester.runAsync(() async {
            final codec = await ui.instantiateImageCodec(_realWebpWithAlpha);
            final frame = await codec.getNextFrame();
            final image = frame.image;
            addTearDown(image.dispose);

            expect(image.width, _size);
            expect(image.height, _size);

            final byteData = await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            );
            expect(byteData, isNotNull);
            final rgba = byteData!.buffer.asUint8List();
            expect(rgba.length, _size * _size * 4);

            for (var y = 0; y < _size; y++) {
              for (var x = 0; x < _size; x++) {
                final pixel = _pixelAt(rgba, x, y);
                if (_isCenter(x, y)) {
                  expect(
                    pixel,
                    [255, 0, 0, 255],
                    reason:
                        'center pixel ($x,$y) must decode as fully-opaque '
                        'pure red',
                  );
                } else {
                  // The specific regression this requirement is worried
                  // about: alpha silently forced to 255 (opaque) with black
                  // (or any other) RGB underneath, instead of staying
                  // transparent. Checking alpha is exactly 0 rules that out
                  // directly — an alpha of 255 here would be exactly that
                  // historical bug reproducing on this SDK.
                  expect(
                    pixel[3],
                    0,
                    reason:
                        'border pixel ($x,$y) must decode as fully '
                        'transparent (alpha=0), not composited onto an opaque '
                        'background',
                  );
                }
              }
            }
          });
        },
      );
    },
  );
}
