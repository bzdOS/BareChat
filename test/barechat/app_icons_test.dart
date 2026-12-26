// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The icons the app ships are the icon of the design: the accent gradient, the
// white mark, and the shape each platform wants. They are read from the files
// that go into the builds: for iOS and macOS those are the set in
// scripts/brand/icons, which scripts/stamp_app_icons.py copies into the working
// copy before the build. The set made by hand before this one was a black
// bubble on a transparent ground, the web icons were another colour, and the
// FluffyChat artwork was still in the About dialog, and no test looked at any
// of it.
//
// The pictures come from assets/logo/vector by scripts/gen_logo.py; a file that
// is out of date or drawn by hand fails here.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

/// The two ends of the gradient of the icon (#12996F, #0B5A44).
const _start = [0x12, 0x99, 0x6F];
const _end = [0x0B, 0x5A, 0x44];

/// Where the left side of the bubble is, as a share of the side of the icon:
/// the mark is 58% wide and 21% from the edge, its left stroke is at 3.5 of 24.
const _strokeX = 0.21 + 0.58 * 3.5 / 24;
const _strokeY = 0.488;

class _Px {
  const _Px(this.r, this.g, this.b, this.a);
  final int r;
  final int g;
  final int b;
  final int a;
  @override
  String toString() => 'rgba($r, $g, $b, $a)';
}

class _Img {
  _Img(this.path, this.w, this.h, this._d);
  final String path;
  final int w;
  final int h;
  final ByteData _d;

  _Px at(int x, int y) {
    final i = (y * w + x) * 4;
    return _Px(
      _d.getUint8(i),
      _d.getUint8(i + 1),
      _d.getUint8(i + 2),
      _d.getUint8(i + 3),
    );
  }

  /// The pixel at a share of the width and of the height (the pixel the point
  /// falls in, so a line that is whole pixels wide is hit at any size).
  _Px share(double fx, double fy) =>
      at((fx * w).floor().clamp(0, w - 1), (fy * h).floor().clamp(0, h - 1));
}

Future<_Img> _load(WidgetTester t, String path) async {
  final img = await t.runAsync(() async {
    final codec = await ui.instantiateImageCodec(File(path).readAsBytesSync());
    final frame = await codec.getNextFrame();
    final data = await frame.image.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    return _Img(path, frame.image.width, frame.image.height, data!);
  });
  return img!;
}

Matcher _isColour(List<int> rgb, {int tolerance = 6}) => predicate<_Px>(
  (p) =>
      p.a == 255 &&
      (p.r - rgb[0]).abs() <= tolerance &&
      (p.g - rgb[1]).abs() <= tolerance &&
      (p.b - rgb[2]).abs() <= tolerance,
  'is opaque and within $tolerance of rgb(${rgb.join(', ')})',
);

final Matcher _isWhite = predicate<_Px>(
  (p) => p.a == 255 && p.r >= 250 && p.g >= 250 && p.b >= 250,
  'is opaque white',
);

final Matcher _isClear = predicate<_Px>((p) => p.a == 0, 'is transparent');

final Matcher _isGreen = predicate<_Px>(
  (p) =>
      p.a == 255 && p.r < 40 && p.g > 80 && p.g < 170 && p.b > 50 && p.b < 130,
  'is opaque green of the gradient',
);

/// Colour type of a PNG file, from its header: 2 is RGB, 6 is RGBA.
int _pngColourType(String path) {
  final b = File(path).readAsBytesSync();
  expect(b.sublist(1, 4), ascii.encode('PNG'), reason: '$path is not a PNG');
  return b[25];
}

void main() {
  // The names and sizes come from the Xcode sets, the pictures from the set the
  // Apple builds are stamped with.
  const iosSet = 'ios/Runner/Assets.xcassets/AppIcon.appiconset';
  const macosSet = 'macos/Runner/Assets.xcassets/AppIcon.appiconset';
  const ios = 'scripts/brand/icons/ios';
  const macos = 'scripts/brand/icons/macos';

  group('iOS: a square with no transparency, the system rounds it', () {
    test(
      'every icon of the set is there, as big as the set says, with no alpha channel',
      () {
        final set =
            jsonDecode(File('$iosSet/Contents.json').readAsStringSync()) as Map;
        final images = (set['images'] as List).cast<Map>();
        expect(images, isNotEmpty);
        for (final i in images) {
          final name = i['filename'] as String?;
          if (name == null) continue;
          final path = '$ios/$name';
          expect(File(path).existsSync(), isTrue, reason: path);
          final side =
              (double.parse((i['size'] as String).split('x').first) *
                      int.parse((i['scale'] as String).replaceAll('x', '')))
                  .round();
          final b = File(path).readAsBytesSync();
          final view = ByteData.sublistView(Uint8List.fromList(b));
          expect(
            [view.getUint32(16), view.getUint32(20)],
            [side, side],
            reason: '$path is not $side px',
          );
          expect(
            _pngColourType(path),
            2,
            reason: '$path has an alpha channel: the App Store refuses it',
          );
        }
      },
    );

    testWidgets(
      'the 1024 icon is the gradient from corner to corner with the white mark',
      (t) async {
        final img = await _load(t, '$ios/Icon-App-1024x1024@1x.png');
        expect(img.at(2, 2), _isColour(_start));
        expect(img.at(img.w - 3, img.h - 3), _isColour(_end));
        expect(img.share(_strokeX, _strokeY), _isWhite);
        expect(
          img.share(0.5, 0.45),
          _isGreen,
          reason: 'inside the bubble: the gradient shows',
        );
      },
    );
  });

  group('macOS: a rounded square inside a transparent margin', () {
    testWidgets('the 1024 icon', (t) async {
      final img = await _load(t, '$macos/app_icon_1024.png');
      expect(img.at(0, 0), _isClear);
      expect(img.at(50, 512), _isClear, reason: 'the margin of the icon grid');
      expect(img.at(110, 110), _isClear, reason: 'the rounded corner');
      expect(img.at(512, 130), _isGreen);
      // The body is 824 of 1024, its left stroke at 0.294 of the body.
      expect(
        img.share((100 + 824 * _strokeX) / 1024, (100 + 824 * _strokeY) / 1024),
        _isWhite,
      );
    });

    test('the Contents.json names only files that are there', () {
      final set =
          jsonDecode(File('$macosSet/Contents.json').readAsStringSync()) as Map;
      for (final i in (set['images'] as List).cast<Map>()) {
        final name = i['filename'] as String?;
        if (name != null)
          expect(File('$macos/$name').existsSync(), isTrue, reason: name);
      }
    });
  });

  group('Android: the same drawing in every layer and density', () {
    const res = 'android/app/src/main/res';
    const launcher = {
      'mdpi': 48,
      'hdpi': 72,
      'xhdpi': 96,
      'xxhdpi': 144,
      'xxxhdpi': 192,
    };

    testWidgets('the launcher icon is the rounded square', (t) async {
      for (final MapEntry(key: dpi, value: side) in launcher.entries) {
        final img = await _load(t, '$res/mipmap-$dpi/ic_launcher.png');
        expect([img.w, img.h], [side, side], reason: img.path);
        expect(img.at(0, 0), _isClear, reason: img.path);
        expect(img.share(0.5, 0.1), _isGreen, reason: img.path);
        expect(img.share(0.5, 0.45), _isGreen, reason: img.path);
      }
    });

    testWidgets('the adaptive layers', (t) async {
      for (final MapEntry(key: dpi, value: legacy) in launcher.entries) {
        final side = legacy * 108 ~/ 48;
        final dir = '$res/drawable-$dpi';
        final back = await _load(t, '$dir/ic_launcher_background.png');
        expect([back.w, back.h], [side, side], reason: back.path);
        expect(
          back.at(1, 1),
          _isColour(_start, tolerance: 8),
          reason: back.path,
        );
        expect(
          back.at(side - 2, side - 2),
          _isColour(_end, tolerance: 8),
          reason: back.path,
        );
        for (final layer in ['foreground', 'monochrome']) {
          final img = await _load(t, '$dir/ic_launcher_$layer.png');
          expect([img.w, img.h], [side, side], reason: img.path);
          expect(
            img.share(_strokeX, _strokeY).a,
            greaterThan(200),
            reason: img.path,
          );
          expect(
            img.share(0.5, 0.45),
            _isClear,
            reason: '${img.path}: an outline',
          );
        }
      }
    });

    testWidgets('the splash and the notification icon', (t) async {
      for (final dpi in launcher.keys) {
        final splash = await _load(t, '$res/drawable-$dpi/splash.png');
        // the icon takes the middle half
        expect(splash.share(0.5, 0.3), _isGreen, reason: splash.path);
        expect(splash.share(0.1, 0.1), _isClear, reason: splash.path);
        final note = await _load(
          t,
          '$res/drawable-$dpi/notifications_icon.png',
        );
        expect(
          note.share(3.5 / 24, 0.48).a,
          greaterThan(200),
          reason: note.path,
        );
        expect(note.share(0.5, 0.45), _isClear, reason: note.path);
      }
    });

    test('the vector layers carry the path of the source', () {
      final d = RegExp(
        r'<path d="([^"]+)"',
      ).firstMatch(File('assets/logo/vector/logo.svg').readAsStringSync())![1]!;
      for (final layer in ['foreground', 'monochrome']) {
        expect(
          File('$res/drawable/ic_launcher_$layer.xml').readAsStringSync(),
          contains('android:pathData="$d"'),
        );
      }
    });
  });

  group('Windows: one file with every side', () {
    testWidgets('each image is the rounded square with the mark', (t) async {
      final bytes = File(
        'windows/runner/resources/app_icon.ico',
      ).readAsBytesSync();
      final view = ByteData.sublistView(bytes);
      final sides = <int>[];
      for (var i = 0; i < view.getUint16(4, Endian.little); i++) {
        final at = 6 + 16 * i;
        final side = bytes[at] == 0 ? 256 : bytes[at];
        sides.add(side);
        final png = bytes.sublist(
          view.getUint32(at + 12, Endian.little),
          view.getUint32(at + 12, Endian.little) +
              view.getUint32(at + 8, Endian.little),
        );
        final img = (await t.runAsync(() async {
          final frame = await (await ui.instantiateImageCodec(
            png,
          )).getNextFrame();
          final data = await frame.image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          return _Img(
            'ico $side',
            frame.image.width,
            frame.image.height,
            data!,
          );
        }))!;
        expect([img.w, img.h], [side, side]);
        expect(
          img.at(0, 0).a,
          lessThan(64),
          reason: '$side: the rounded corner',
        );
        expect(
          img.share(0.5, 0.45),
          _isGreen,
          reason: '$side: inside the bubble',
        );
        final brightest = [
          for (var x = 0; x < side ~/ 2; x++)
            img.at(x, (side * _strokeY).floor()).r,
        ].reduce((a, b) => a > b ? a : b);
        expect(
          brightest,
          greaterThan(200),
          reason: '$side: the left stroke reads',
        );
      }
      expect(sides, containsAll([16, 24, 32, 48, 256]));
    });
  });

  group('web: the square of the design, in the tab and installed', () {
    const files = {
      'web/favicon.png': 16,
      'web/icons/Icon-16.png': 16,
      'web/icons/Icon-32.png': 32,
      'web/icons/Icon-48.png': 48,
      'web/icons/Icon-192.png': 192,
      'web/icons/Icon-512.png': 512,
      'web/icons/Icon-maskable-192.png': 192,
      'web/icons/Icon-maskable-512.png': 512,
      'android/fastlane/metadata/android/en-US/images/icon.png': 512,
    };

    testWidgets('every picture is the gradient with the mark', (t) async {
      for (final MapEntry(key: path, value: side) in files.entries) {
        final img = await _load(t, path);
        expect([img.w, img.h], [side, side], reason: path);
        expect(img.at(0, 0), _isColour(_start, tolerance: 14), reason: path);
        expect(img.share(0.5, 0.45), _isGreen, reason: path);
        final brightest = [
          for (var x = 0; x < side ~/ 2; x++)
            img.at(x, (side * _strokeY).floor()).r,
        ].reduce((a, b) => a > b ? a : b);
        expect(brightest, greaterThan(200), reason: '$path: the left stroke');
      }
    });

    test('nothing in web/icons is left out, and the colour is the accent', () {
      final there = [for (final f in Directory('web/icons').listSync()) f.path];
      expect(files.keys, containsAll(there));
      final manifest =
          jsonDecode(File('web/manifest.json').readAsStringSync()) as Map;
      expect(manifest['theme_color'], '#0E7A5C');
      for (final icon in (manifest['icons'] as List).cast<Map>()) {
        expect(files.keys, contains('web/${icon['src']}'));
      }
    });
  });

  group('where the icon is shown as a picture', () {
    for (final path in [
      'assets/logo/img/logo_standalone.png',
      'assets/logo/mini/logo_mini.png',
    ]) {
      testWidgets('$path is the full-bleed gradient with the mark', (t) async {
        final img = await _load(t, path);
        expect(img.at(1, 1), _isColour(_start));
        expect(img.at(img.w - 2, img.h - 2), _isColour(_end));
        expect(img.share(_strokeX, _strokeY), _isWhite);
      });
    }

    testWidgets('the logo is the rounded square', (t) async {
      final img = await _load(t, 'assets/logo/img/logo.png');
      expect(img.at(0, 0), _isClear);
      expect(img.share(_strokeX, _strokeY), _isWhite);
    });
  });
}
