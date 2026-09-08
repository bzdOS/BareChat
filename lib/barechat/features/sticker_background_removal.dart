// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
/// purpose: REQ-EMOJI-004 — a deliberately narrow, non-ML "automatic
/// background removal" for imported sticker images: flood-fills
/// transparency inward from all four corners wherever the connected
/// region's color stays close to the corners' own (averaged) reference
/// color. This covers the common case of a sticker rendered on a plain/
/// solid-ish canvas (sticker-generator output, simple hand-made packs),
/// which is the majority of real-world sticker images, but it is NOT
/// subject/foreground segmentation: a genuinely busy/photographic
/// background will fail this pass's own corner-agreement safety check
/// and come back completely untouched rather than being guessed at.
///
/// Built entirely on `dart:ui` (decode/encode + raw RGBA pixel access),
/// the same pattern already used by image_editor_ops.dart's crop/rotate —
/// no new package dependency, works identically on every platform this
/// app ships (including in `flutter test`, unlike a native/platform-
/// channel ML plugin would).
///
/// See the REQ-EMOJI-004 audit entry (requirements/audit/emoji_stickers.xml)
/// for why a real on-device ML alternative (image_background_remover +
/// flutter_onnxruntime on pub.dev) was investigated but not wired in
/// instead of/alongside this heuristic.
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

class _Rgba {
  final int r, g, b, a;
  const _Rgba(this.r, this.g, this.b, this.a);
}

_Rgba _pixelAt(Uint8List rgba, int width, int x, int y) {
  final o = (y * width + x) * 4;
  return _Rgba(rgba[o], rgba[o + 1], rgba[o + 2], rgba[o + 3]);
}

/// Squared Euclidean distance over R/G/B only — alpha is handled
/// separately by callers, since a fully-transparent pixel should always
/// count as "background" regardless of whatever's in its (often
/// meaningless, e.g. premultiplied-to-zero) RGB.
int _colorDistSq(int r1, int g1, int b1, int r2, int g2, int b2) {
  final dr = r1 - r2, dg = g1 - g2, db = b1 - b2;
  return dr * dr + dg * dg + db * db;
}

/// 8-connected neighbor offsets (includes diagonals) so a single-pixel-
/// wide diagonal seam of background doesn't get left behind un-filled.
const _kNeighborOffsets = [
  (-1, -1), (0, -1), (1, -1),
  (-1, 0), (1, 0),
  (-1, 1), (0, 1), (1, 1),
];

/// Removes a plain/solid-colored background from [image] by flood-filling
/// transparency inward from all four corners.
///
/// Safety behavior — this function returns [image] *completely unchanged*
/// (same pixels) whenever:
/// - the image is smaller than 2x2 (nothing sensible to flood-fill), or
/// - all four corners are already fully transparent (nothing left to do —
///   see the "already-correctly-transparent sticker" case), or
/// - the opaque corners don't agree with each other on roughly one color
///   (a real photographic/busy background, or a subject that touches
///   every corner) — this is what keeps the heuristic from ever guessing
///   at a subject boundary it has no real way to detect.
///
/// [tolerance] is a per-channel distance budget: a pixel counts as
/// "background" if its RGB is within [tolerance] of the reference
/// background color in squared-Euclidean terms (`3 * tolerance^2`) —
/// generous enough to absorb light anti-aliasing at the subject's edge,
/// tight enough not to bleed into a differently-colored subject.
/// [cornerAgreementTolerance] is the same kind of budget, but for how far
/// the four corners themselves may differ from each other before the
/// image is treated as having no single clear background to key on.
Future<ui.Image> removeSolidBackground(
  ui.Image image, {
  int tolerance = 40,
  int cornerAgreementTolerance = 24,
}) async {
  final width = image.width, height = image.height;
  if (width < 2 || height < 2) return image;

  final byteData = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  if (byteData == null) return image;
  final src = byteData.buffer.asUint8List();

  final corners = [
    _pixelAt(src, width, 0, 0),
    _pixelAt(src, width, width - 1, 0),
    _pixelAt(src, width, 0, height - 1),
    _pixelAt(src, width, width - 1, height - 1),
  ];
  final opaqueCorners = corners.where((c) => c.a > 0).toList();
  if (opaqueCorners.isEmpty) {
    // Every corner is already transparent — there's nothing this pass
    // would add, and re-deriving a reference color from fully-transparent
    // (often (0,0,0,0)-padded) pixels would just be noise.
    return image;
  }

  final refR = (opaqueCorners.map((c) => c.r).reduce((a, b) => a + b) / opaqueCorners.length).round();
  final refG = (opaqueCorners.map((c) => c.g).reduce((a, b) => a + b) / opaqueCorners.length).round();
  final refB = (opaqueCorners.map((c) => c.b).reduce((a, b) => a + b) / opaqueCorners.length).round();

  final agreementLimit = cornerAgreementTolerance * cornerAgreementTolerance * 3;
  for (final c in opaqueCorners) {
    if (_colorDistSq(c.r, c.g, c.b, refR, refG, refB) > agreementLimit) {
      // The corners don't agree on one background color — could be a
      // busy/photographic background, or a subject that reaches every
      // corner. Leave the image alone rather than guess.
      return image;
    }
  }

  final toleranceSq = tolerance * tolerance * 3;
  bool isBackground(_Rgba p) => p.a == 0 || _colorDistSq(p.r, p.g, p.b, refR, refG, refB) <= toleranceSq;

  final out = Uint8List.fromList(src);
  final visited = Uint8List(width * height);
  final queue = <int>[];

  void trySeed(int x, int y) {
    final idx = y * width + x;
    if (visited[idx] != 0) return;
    if (!isBackground(_pixelAt(src, width, x, y))) return;
    visited[idx] = 1;
    queue.add(idx);
  }

  trySeed(0, 0);
  trySeed(width - 1, 0);
  trySeed(0, height - 1);
  trySeed(width - 1, height - 1);

  var head = 0;
  while (head < queue.length) {
    final idx = queue[head++];
    out[idx * 4 + 3] = 0;
    final x = idx % width, y = idx ~/ width;
    for (final (dx, dy) in _kNeighborOffsets) {
      final nx = x + dx, ny = y + dy;
      if (nx < 0 || nx >= width || ny < 0 || ny >= height) continue;
      final nIdx = ny * width + nx;
      if (visited[nIdx] != 0) continue;
      if (!isBackground(_pixelAt(src, width, nx, ny))) continue;
      visited[nIdx] = 1;
      queue.add(nIdx);
    }
  }

  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(out, width, height, ui.PixelFormat.rgba8888, completer.complete);
  return completer.future;
}

/// Convenience wrapper for the sticker-import path: decode [bytes] (any
/// format Flutter's codec supports — PNG/WebP/...), run
/// [removeSolidBackground] over it, and re-encode as PNG (lossless, and
/// PNG is always able to represent the resulting alpha channel regardless
/// of the source format).
Future<Uint8List> removeSolidBackgroundBytes(Uint8List bytes, {int tolerance = 40}) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  final processed = await removeSolidBackground(frame.image, tolerance: tolerance);
  final data = await processed.toByteData(format: ui.ImageByteFormat.png);
  if (data == null) {
    throw StateError('Failed to encode background-removed sticker image to PNG');
  }
  return data.buffer.asUint8List();
}
