// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

// A real, decodable 3-frame animated GIF (8x8, solid red/green/blue frames)
// with distinct, hand-verified per-frame delay times encoded in its
// Graphic Control Extension blocks: 13, 37, 61 centiseconds (i.e. 130ms,
// 370ms, 610ms). Generated with Python/Pillow:
//
//   Image.new("RGB", (8, 8), color).convert("P", palette=Image.ADAPTIVE, ...)
//   frames[0].save(path, save_all=True, append_images=frames[1:],
//                  duration=[130, 370, 610], loop=0, disposal=2)
//
// The three delays were deliberately chosen to be: (1) well above the ~20ms
// "near-zero delay" threshold some GIF tooling special-cases as "as fast as
// possible", (2) all different from one another, so a decoder that silently
// substitutes one fixed/default duration for every frame would be caught,
// and (3) not simple integer multiples of one another, so a systematic
// unit-conversion bug (e.g. confusing centiseconds with milliseconds,
// off-by-10) could not "accidentally" produce a passing result.
//
// Ground truth for the expected millisecond durations below was obtained by
// manually parsing the raw GIF byte stream (scanning for `21 F9 04` Graphic
// Control Extension blocks and reading the little-endian delay-time field
// at offset+4/+5) *independent of Pillow's higher-level API and independent
// of Flutter's own decoder* — confirmed to be exactly [13, 37, 61]
// centiseconds. This is the file this constant actually encodes, not just
// what Pillow's docs claim it encodes.
const String _animatedGif3Frames =
    'R0lGODlhCAAIAIEAANweHgAAAAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQIDQAAACwA'
    'AAAACAAIAAAIDwABCBxIsKDBgwgTKkwYEAAh+QQIJQAAACwAAAAACAAIAIEeyCgAAAAAAAAA'
    'AAAIDwABCBxIsKDBgwgTKkwYEAAh+QQIPQAAACwAAAAACAAIAIEoPOYAAAAAAAAAAAAIDwAB'
    'CBxIsKDBgwgTKkwYEAA7';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // covers: REQ-EMOJI-011
  // covers: REQ-MEDIA-032 C1 (TEST-WEAK: proves dart:ui's multi-frame codec
  // preserves per-frame timing — the mechanism message_bubble.dart's plain
  // Image.network(...) relies on for GIF animation — but does not itself
  // pump a BCMessageBubble/GIF message, so it does not observe the
  // requirement's own rendering path.)
  group('GIF frame timing (REQ-EMOJI-011)', () {
    test(
      "dart:ui's built-in multi-frame codec (the same decoder BareChat "
      'relies on for every Image.memory/Image.network GIF — see '
      'message_bubble.dart, which does no custom frame-stepping of its '
      'own) preserves each frame\'s encoded delay time instead of playing '
      'them all back at a fixed/default speed',
      () async {
        final bytes = base64Decode(_animatedGif3Frames);

        // Sanity-check the fixture itself still carries what this test
        // thinks it does, independent of both Pillow and dart:ui: scan the
        // raw bytes for the 3 Graphic Control Extension blocks and read
        // their delay-time fields directly, the same way any GIF decoder
        // (including Skia's, which dart:ui uses under the hood) must.
        final rawDelaysCentiseconds = <int>[];
        for (var i = 0; i < bytes.length - 7; i++) {
          if (bytes[i] == 0x21 && bytes[i + 1] == 0xF9 && bytes[i + 2] == 0x04) {
            rawDelaysCentiseconds.add(bytes[i + 4] | (bytes[i + 5] << 8));
          }
        }
        expect(
          rawDelaysCentiseconds,
          [13, 37, 61],
          reason:
              'fixture sanity check failed — the embedded GIF no longer '
              'encodes the delays this test assumes',
        );
        final expectedDurations = rawDelaysCentiseconds
            .map((cs) => Duration(milliseconds: cs * 10))
            .toList();

        final codec = await ui.instantiateImageCodec(bytes);
        expect(
          codec.frameCount,
          3,
          reason: "dart:ui didn't recognise this as a 3-frame animated GIF",
        );

        final actualDurations = <Duration>[];
        for (var i = 0; i < codec.frameCount; i++) {
          final frame = await codec.getNextFrame();
          actualDurations.add(frame.duration);
          // Every frame really did decode to real pixel data (8x8), not a
          // placeholder — otherwise a "no crash but blank/static" bug would
          // slip past a duration-only check.
          expect(frame.image.width, 8);
          expect(frame.image.height, 8);
          frame.image.dispose();
        }

        expect(
          actualDurations,
          expectedDurations,
          reason:
              'dart:ui.instantiateImageCodec must report each frame\'s '
              'ACTUAL encoded GIF delay (130ms/370ms/610ms), not a fixed '
              'default and not a scaled/mis-unit value — this is the exact '
              'mechanism (Flutter\'s built-in multi-frame codec) that '
              'every animated GIF/sticker in BareChat plays back through, '
              'since message_bubble.dart never overrides frame timing '
              'itself. If this assertion ever fails on a given engine '
              'build, that failure — not a code review — is the real '
              'signal that issue #29/#22 ("GIFs play too fast") could '
              'still reproduce.',
        );
      },
    );
  });
}
