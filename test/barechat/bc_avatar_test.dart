// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MISC-001 gap: BCAvatar's fallback letter was computed as
// `name![0].toUpperCase()`, which takes only the first UTF-16 *code unit*
// of the display name. For a name starting with a non-BMP Unicode
// character (many emoji included), that character is encoded as a
// surrogate pair, and `name![0]` is only half of it — an unpaired
// surrogate that Flutter's text layout cannot render as the intended
// glyph. This exercises the fix: computing the fallback letter from
// `runes` (Unicode scalar values) instead, so the whole code point comes
// through.
import 'package:barechat/barechat/features/media_request.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

String _download(String mxc) =>
    resolveMxcUrl(mxc, homeserver: 'https://example.org', userId: null);

void main() {
  Future<String> fallbackLetterFor(WidgetTester tester, String name) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: BCAvatar(name: name)),
      ),
    );
    final textWidget = tester.widget<Text>(find.byType(Text));
    return textWidget.data!;
  }

  // covers: REQ-MISC-001
  // covers: REQ-MEDIA-017
  testWidgets('plain ASCII name falls back to its first letter, uppercased', (
    tester,
  ) async {
    expect(await fallbackLetterFor(tester, 'alice'), 'A');
  });

  testWidgets(
    'non-BMP leading character (surrogate pair) renders whole, not a half-surrogate',
    (tester) async {
      // U+1F600 GRINNING FACE — encoded in UTF-16 as the surrogate pair
      // 0xD83D 0xDE00. `name![0]` would yield the lone 0xD83D code unit;
      // `runes.first` yields the full 0x1F600 code point.
      const emojiName = '😀stagram';
      final letter = await fallbackLetterFor(tester, emojiName);
      expect(letter, String.fromCharCode(emojiName.runes.first));
      // Sanity: this is NOT the broken lone leading surrogate that the old
      // `name![0]` computation would have produced.
      expect(letter, isNot(emojiName[0]));
      expect(letter.length, 2); // the emoji's own UTF-16 length (a full pair)
    },
  );

  testWidgets('empty name falls back to "?"', (tester) async {
    expect(await fallbackLetterFor(tester, ''), '?');
  });

  testWidgets('null name falls back to "?"', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: BCAvatar(name: null))),
    );
    final textWidget = tester.widget<Text>(find.byType(Text));
    expect(textWidget.data, '?');
  });

  group(
    'REQ-MISC-014 (FC #2809): avatar images decode at display size, not full resolution',
    () {
      testWidgets(
        'a real avatar URL is wrapped in a ResizeImage sized to radius * devicePixelRatio',
        (tester) async {
          await tester.pumpWidget(
            MediaQuery(
              data: const MediaQueryData(devicePixelRatio: 2.0),
              child: MaterialApp(
                home: Scaffold(
                  body: BCAvatar(
                    avatarUrl: 'mxc://example.org/avatar',
                    resolveMxc: _download,
                    radius: 20,
                  ),
                ),
              ),
            ),
          );

          final circleAvatar = tester.widget<CircleAvatar>(
            find.byType(CircleAvatar),
          );
          final image = circleAvatar.backgroundImage;
          expect(
            image,
            isA<ResizeImage>(),
            reason:
                'a bare MediaImage decodes at the source\'s full '
                'resolution on every repaint — expensive for an oversized or '
                'continuously-repainting animated avatar',
          );
          final resize = image as ResizeImage;
          expect(resize.imageProvider, isA<MediaImage>());
          expect(
            (resize.imageProvider as MediaImage).url,
            _download('mxc://example.org/avatar'),
          );
          // radius 20 -> 40 logical px diameter * devicePixelRatio 2.0 = 80px.
          expect(resize.width, 80);
          expect(resize.height, 80);
        },
      );

      testWidgets(
        'a larger radius requests a proportionally larger decode size',
        (tester) async {
          await tester.pumpWidget(
            MediaQuery(
              data: const MediaQueryData(devicePixelRatio: 1.0),
              child: MaterialApp(
                home: Scaffold(
                  body: BCAvatar(
                    avatarUrl: 'mxc://example.org/big',
                    resolveMxc: _download,
                    radius: 64,
                  ),
                ),
              ),
            ),
          );

          final circleAvatar = tester.widget<CircleAvatar>(
            find.byType(CircleAvatar),
          );
          final resize = circleAvatar.backgroundImage as ResizeImage;
          expect(resize.width, 128); // 64 * 2 * 1.0
          expect(resize.height, 128);
        },
      );
    },
  );

  // covers: REQ-THEME-013 C1
  group(
    'REQ-THEME-013 (FC #727): avatar transparency shows the page background through',
    () {
      testWidgets(
        'an avatar with a real image forces backgroundColor transparent, so any '
        'transparent pixels in that image show the page behind it, not a themed fill',
        (tester) async {
          await tester.pumpWidget(
            const MaterialApp(
              home: Scaffold(
                body: BCAvatar(
                  avatarUrl: 'mxc://example.org/avatar',
                    resolveMxc: _download,
                  name: 'Alice',
                ),
              ),
            ),
          );

          final circleAvatar = tester.widget<CircleAvatar>(
            find.byType(CircleAvatar),
          );
          expect(
            circleAvatar.backgroundColor,
            Colors.transparent,
            reason:
                'CircleAvatar always paints a solid backgroundColor behind its '
                'backgroundImage unless forced transparent — without this, a '
                'transparent-PNG avatar would show a themed fill instead of the '
                'real page background behind it',
          );
        },
      );

      testWidgets(
        'the letter-fallback avatar (no image) keeps CircleAvatar\'s normal themed '
        'fill instead — there is no image whose transparent pixels need to show through',
        (tester) async {
          await tester.pumpWidget(
            const MaterialApp(
              home: Scaffold(body: BCAvatar(name: 'Alice')),
            ),
          );

          final circleAvatar = tester.widget<CircleAvatar>(
            find.byType(CircleAvatar),
          );
          expect(circleAvatar.backgroundColor, isNull);
        },
      );
    },
  );
}
