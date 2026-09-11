// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
/// purpose: REQ-EMOJI-024 (Windows desktop half) — a standalone Flutter
/// entry point (never part of the shipped app; built and run only for
/// this one-off verification via `flutter build/run windows -t
/// tool/win_bg_removal_selftest.dart`) that runs the REAL production
/// busy-background-removal pipeline
/// (`removeBackgroundAutomatically` from
/// lib/barechat/features/sticker_background_removal.dart — the exact
/// same function sticker_manager.dart's real import path calls, not a
/// copy or a re-implementation) against a real photographic test image,
/// on a genuinely running Flutter Windows engine (so the real
/// flutter_onnxruntime platform channel is actually registered — unlike
/// `flutter test`, which has no native platform channel on any platform,
/// as this file's own sibling test file documents).
///
/// Fixed, hardcoded I/O paths (this is a throwaway verification tool, not
/// user-facing): reads `C:\barechat\selftest\input.jpg`, writes
/// `C:\barechat\selftest\output.png` (the processed image) and
/// `C:\barechat\selftest\log.txt` (a plain-text report: dimensions, the
/// `hasBusyBackground`/`isBusyBackgroundRemovalSupported` gate readings,
/// and an alpha-channel histogram/spatial-variance summary proving the
/// output is a genuine, non-uniform cutout rather than an all-opaque
/// pass-through or an all-transparent wipe).
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:barechat/barechat/features/sticker_background_removal.dart';
import 'package:flutter/widgets.dart';

const _inputPath = r'C:\barechat\selftest\input.jpg';
const _outputPath = r'C:\barechat\selftest\output.png';
const _logPath = r'C:\barechat\selftest\log.txt';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final log = StringBuffer();
  void say(String s) {
    log.writeln(s);
    // ignore: avoid_print
    print(s);
  }

  try {
    say('REQ-EMOJI-024 Windows self-test starting.');
    say('isBusyBackgroundRemovalSupported = $isBusyBackgroundRemovalSupported');

    final inputBytes = await File(_inputPath).readAsBytes();
    say('input: $_inputPath (${inputBytes.length} bytes)');

    final inputCodec = await ui.instantiateImageCodec(inputBytes);
    final inputFrame = await inputCodec.getNextFrame();
    final inputImage = inputFrame.image;
    say('decoded input image: ${inputImage.width}x${inputImage.height}');

    final busy = await hasBusyBackground(inputImage);
    say('hasBusyBackground(input) = $busy');
    inputImage.dispose();

    final sw = Stopwatch()..start();
    final outputBytes = await removeBackgroundAutomatically(inputBytes);
    sw.stop();
    say('removeBackgroundAutomatically completed in ${sw.elapsedMilliseconds}ms, '
        'output ${outputBytes.length} bytes');

    await File(_outputPath).writeAsBytes(outputBytes);
    say('wrote output: $_outputPath');

    final sameBytes = outputBytes.length == inputBytes.length &&
        _listEquals(outputBytes, inputBytes);
    say('output bytes identical to input bytes = $sameBytes '
        '(false is expected for a genuine transformation)');

    final outCodec = await ui.instantiateImageCodec(outputBytes);
    final outFrame = await outCodec.getNextFrame();
    final outImage = outFrame.image;
    say('decoded output image: ${outImage.width}x${outImage.height}');

    final byteData = await outImage.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (byteData == null) {
      say('FATAL: could not read output raw RGBA bytes');
    } else {
      final rgba = byteData.buffer.asUint8List();
      final width = outImage.width, height = outImage.height;
      final totalPixels = width * height;
      var fullyTransparent = 0, fullyOpaque = 0, partial = 0;
      // Track alpha in a coarse 4x4 grid of regions to show the
      // transparency is spatially *non-uniform* (a real cutout has a
      // shape; a uniform wash of one alpha value everywhere would not).
      final regionAlphaSum = List<int>.filled(16, 0);
      final regionCount = List<int>.filled(16, 0);
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < width; x++) {
          final a = rgba[(y * width + x) * 4 + 3];
          if (a == 0) {
            fullyTransparent++;
          } else if (a == 255) {
            fullyOpaque++;
          } else {
            partial++;
          }
          final rx = (x * 4 ~/ width).clamp(0, 3);
          final ry = (y * 4 ~/ height).clamp(0, 3);
          final region = ry * 4 + rx;
          regionAlphaSum[region] += a;
          regionCount[region]++;
        }
      }
      say('output alpha histogram: fullyTransparent=$fullyTransparent '
          '(${_pct(fullyTransparent, totalPixels)}), '
          'fullyOpaque=$fullyOpaque (${_pct(fullyOpaque, totalPixels)}), '
          'partial=$partial (${_pct(partial, totalPixels)}), '
          'total=$totalPixels');
      final regionAverages = <double>[];
      for (var i = 0; i < 16; i++) {
        regionAverages.add(regionCount[i] == 0 ? 0 : regionAlphaSum[i] / regionCount[i]);
      }
      say('output mean alpha per 4x4 grid region (row-major, 0=fully transparent .. 255=fully opaque):');
      for (var r = 0; r < 4; r++) {
        final row = regionAverages.sublist(r * 4, r * 4 + 4).map((v) => v.toStringAsFixed(1)).join('  ');
        say('  row $r: $row');
      }
      final minRegion = regionAverages.reduce((a, b) => a < b ? a : b);
      final maxRegion = regionAverages.reduce((a, b) => a > b ? a : b);
      say('region alpha spread: min=$minRegion max=$maxRegion delta=${maxRegion - minRegion}');
      final genuineCutout = fullyTransparent > 0 &&
          fullyOpaque > 0 &&
          (maxRegion - minRegion) > 20;
      say('VERDICT genuineAlphaCutout = $genuineCutout '
          '(requires: some fully-transparent pixels AND some fully-opaque pixels AND '
          'a spatially non-uniform alpha distribution across the image, i.e. a real shape '
          'rather than a uniform wash)');
    }
    outImage.dispose();
    say('REQ-EMOJI-024 Windows self-test finished OK.');
  } catch (e, st) {
    log.writeln('FATAL EXCEPTION: $e');
    log.writeln(st.toString());
    // ignore: avoid_print
    print('FATAL EXCEPTION: $e\n$st');
  } finally {
    try {
      await File(_logPath).writeAsString(log.toString());
    } catch (_) {
      // best-effort — stdout already has everything if this fails too.
    }
    exit(0);
  }
}

bool _listEquals(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

String _pct(int part, int total) =>
    total == 0 ? '0%' : '${(100 * part / total).toStringAsFixed(1)}%';
