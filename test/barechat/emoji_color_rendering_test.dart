// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

// A real color-bitmap (CBDT/CBLC) TrueType font containing exactly one
// glyph: U+1F308 (🌈 RAINBOW), subsetted with `pyftsubset` from Google's
// genuine "Noto Color Emoji" font (Copyright 2013 Google Inc., OFL-1.1
// licensed) — the very font this Flutter SDK's own engine bundles at
// engine/src/flutter/txt/third_party/fonts/NotoColorEmoji.ttf for its own
// internal color-emoji text-layout tests. Subsetting to a single glyph
// shrinks the ~4.7MB source font down to ~4KB so it can be inlined here the
// same way other binary test fixtures in this suite are (see
// image_orientation_test.dart's inline base64 JPEG), rather than checking
// in a multi-megabyte binary. `fc-list`/`dpkg` found no color-emoji font
// registered as a *system* font in this sandbox (see the audit entry for
// why that path was checked first and came up empty) — this fixture is
// what makes a real, non-fabricated pixel-level check possible here at
// all, using an actual Google-authored color glyph rather than a
// synthetic stand-in.
const String _notoColorEmojiRainbowSubset =
    'AAEAAAANAIAAAwBQQ0JEVB11takAAANEAAALmENCTEM5PVQGAAAO3AAAAFBHU1VCRHZMdQAADywA'
    'AAAgT1MvMnYCZ9cAAAFgAAAAYGNtYXAAEuZFAAABwAAAAChoZWFkDBx0nQAAAPwAAAA2aGhlYRFk'
    'CAQAAAE8AAAAJGhtdHgJ9gAAAAABNAAAAAZtYXhwAEYAOQAAANwAAAAgbmFtZRToMDUAAAHoAAAB'
    'PHBvc3T7JwCEAAADJAAAACB2aGVhDl4EygAAD1QAAAAkdm10eAnEAAAAAA9MAAAABgABAAAAAgAI'
    'AAIAAAAAAAIAAAABAAEAAABAAC4AAAAAAAEAAAABY9f8asHgXw889QALCAAAAAAAzcLUawAAAADV'
    'Q/HmAAD+DAn2B2wAAAAIAAIAAAAAAAAJ9gAAAAAAAAABAAAHbP4MAAAJ9gAAAAAJ9gABAAAAAAAA'
    'AAAAAAAAAAAAAQAECfYBkAAFAAAFMwWZAAABHgUzBZkAAAPXAGYCEgAAAgAGCQAAAAAAAAAAAAAA'
    'AAAAAAAAAAAAAABHT09HAED/////B2z+DAAAB2wB9AAAAAEAAAAAAAAHbAAAACAAAQAAAAEAAwAK'
    'AAAADAAMAAAAAAAcAAAAAAAAAAEAAfMIAAHzCAAAAAEAAAAHAFoAAwABBAkAAAA0AAAAAwABBAkA'
    'AQAgADQAAwABBAkAAgAOAFQAAwABBAkAAwAgADQAAwABBAkABAAgADQAAwABBAkABQBkAGIAAwAB'
    'BAkABgAcAMYAQwBvAHAAeQByAGkAZwBoAHQAIAAyADAAMQAzACAARwBvAG8AZwBsAGUAIABJAG4A'
    'YwAuAE4AbwB0AG8AIABDAG8AbABvAHIAIABFAG0AbwBqAGkAUgBlAGcAdQBsAGEAcgBWAGUAcgBz'
    'AGkAbwBuACAAMQAuADMAOQA7AEcATwBPAEcAOwBuAG8AdABvAC0AZQBtAG8AagBpADoAMgAwADEA'
    'NwAwADUAMQA4ADoAMAAwADkAOQAxADYANgA0ADYAZQBhADcATgBvAHQAbwBDAG8AbABvAHIARQBt'
    'AG8AagBpAAMAAAAAAAD7JACDAAAAAQAAAAAAAAAAAAAAAAAAAAAAAgAAgIgAZYgAAAuLiVBORw0K'
    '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'
    'AAnEAAAAAAlgAAAAAQAAAAAAAAAAAAAAAAAB';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // covers: REQ-EMOJI-013
  group('Emoji color rendering (REQ-EMOJI-013)', () {
    testWidgets(
      'a real color-bitmap emoji glyph (🌈, U+1F308, from an actual Google '
      'Noto Color Emoji font) paints with genuine multi-channel color, not '
      'as a monochrome/grayscale/desaturated glyph — this is the only way '
      'BareChat renders emoji anywhere (plain Text/SelectableText with no '
      'app-level filtering; see the audit evidence), so this test exercises '
      'exactly the platform font-rendering path the app depends on',
      (tester) async {
        // A tight, known-size surface so the RepaintBoundary captures
        // exactly the 200x200 area the Container below requests, instead
        // of the full (and unrelated) default test window size.
        await tester.binding.setSurfaceSize(const Size(200, 200));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final fontBytes = base64Decode(_notoColorEmojiRainbowSubset);
        final byteData = ByteData.view(
          Uint8List.fromList(fontBytes).buffer,
        );
        final loader = FontLoader('TestNotoColorEmojiRainbow')
          ..addFont(Future<ByteData>.value(byteData));
        await loader.load();

        final boundaryKey = GlobalKey();
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: RepaintBoundary(
              key: boundaryKey,
              child: ColoredBox(
                color: const Color(0xFF000000),
                child: const Center(
                  child: Text(
                    '\u{1F308}', // 🌈 rainbow — the exact glyph baked into
                    // the subsetted font fixture above.
                    style: TextStyle(
                      fontFamily: 'TestNotoColorEmojiRainbow',
                      fontSize: 160,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        // `RenderRepaintBoundary.toImage()` must run inside `runAsync()`
        // here — this codebase already hit (and documented, in
        // image_editor_test.dart) the same known-hard interaction between
        // plain `await` on `toImage()`/`toByteData()` and the widget-test
        // frame scheduler, which reliably hangs the test binding during
        // VM-service teardown instead of completing. `runAsync()` runs the
        // real async I/O outside the fake test zone and sidesteps it.
        late Uint8List bytes;
        await tester.runAsync(() async {
          final boundary =
              boundaryKey.currentContext!.findRenderObject()
                  as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 1.0);
          final pixelData = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          expect(pixelData, isNotNull);
          bytes = pixelData!.buffer.asUint8List();
          image.dispose();
        });

        var nonBackgroundPixels = 0;
        var colorfulPixels = 0;
        for (var i = 0; i + 3 < bytes.length; i += 4) {
          final r = bytes[i];
          final g = bytes[i + 1];
          final b = bytes[i + 2];
          // Skip pixels indistinguishable from the pure-black background
          // (i.e. not part of the rendered glyph at all).
          if (r < 12 && g < 12 && b < 12) continue;
          nonBackgroundPixels++;
          final maxc = math.max(r, math.max(g, b));
          final minc = math.min(r, math.min(g, b));
          // A pure grayscale/monochrome pixel has R == G == B (maxc - minc
          // == 0). Real anti-aliasing noise aside, a generous threshold of
          // 20/255 is used so only genuinely-desaturated pixels count as
          // "not colorful" — this is the exact test issue #1803 needs: is
          // the glyph rendering in color, or is it coming out desaturated?
          if (maxc - minc > 20) colorfulPixels++;
        }

        expect(
          nonBackgroundPixels,
          greaterThan(500),
          reason:
              'the glyph did not paint any visible pixels at all — this '
              "engine build's text layout may not support CBDT/CBLC "
              'color-bitmap glyphs, which would need investigating '
              'separately from the color-fidelity question this test '
              'targets',
        );
        expect(
          colorfulPixels,
          greaterThan(nonBackgroundPixels ~/ 4),
          reason:
              'the rainbow emoji rendered with $nonBackgroundPixels visible '
              'pixels but only $colorfulPixels had real R/G/B variation — '
              'most of the glyph came out desaturated/grayscale, which is '
              'exactly the bug class in issue #1803',
        );
      },
    );
  });
}
