// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BC_AVATAR
/// purpose: Shared avatar widget — resolves an mxc:// url and falls back
///   to the first letter of the name when there's no avatar.
// END_BC_AVATAR
import 'package:barechat/barechat/generated/design_tokens.g.dart' show BCPalette;
import 'dart:math' as math;

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter/material.dart';

class BCAvatar extends StatelessWidget {
  /// Raw mxc:// url or already-resolved http url. Empty/null → text fallback.
  final String? avatarUrl;
  final String? name;
  final double radius;
  final String Function(String mxc)? resolveMxc;

  const BCAvatar({
    super.key,
    this.avatarUrl,
    this.name,
    this.radius = 20,
    this.resolveMxc,
  });

  /// REQ-MISC-014 (FC #2809, "100% CPU usage of one core when animated room
  /// avatar onscreen"): wraps a plain [NetworkImage] so it decodes (and, for
  /// an animated GIF/WebP, decodes *each frame*) at roughly the pixel size
  /// this avatar is actually displayed at, instead of the source image's
  /// full/native resolution — a bare `NetworkImage` handed straight to
  /// `CircleAvatar.backgroundImage` had no such hint, so every repaint of
  /// an oversized (or animated, hence *continuously* repainting) avatar
  /// re-decoded/composited at full size for no visual benefit at a typical
  /// 14-40px display radius. This does not stop an animated avatar from
  /// animating (that's inherent to `DecorationImage` supporting multi-frame
  /// `ImageProvider`s, not something to special-case away here) — it only
  /// cuts the cost of each frame, so it's a real, contributing mitigation,
  /// not a full fix for every referenced perf issue (the performance requirements it cites stay open).
  static ImageProvider _resized(
    String url,
    double radius,
    double devicePixelRatio,
  ) {
    final targetPx = (radius * 2 * devicePixelRatio).round().clamp(1, 4096);
    // REQ-MEDIA-039/041: see resolveMxcUrl's doc comment in
    // barechat_backend.dart — a `resolveMxc`-built URL now points at the
    // authenticated media endpoint, which needs this header on every
    // request or every avatar 401s.
    return ResizeImage(
      NetworkImage(url, headers: BareChatBackend().mediaAuthHeaders),
      width: targetPx,
      height: targetPx,
    );
  }

  /// Smallest letter size that stays legible; mini avatars (radius 8) used
  /// to get 6.8 px, where Cyrillic И read as Latin I.
  static const double minLetterFontSize = 10;

  /// Font size of the fallback letter for an avatar of [radius].
  static double letterFontSize(double radius) =>
      math.max(radius * 0.85, minLetterFontSize);

  /// Upper-cased first grapheme of [name], or '?' when there is none.
  static String initialOf(String? name) {
    final n = name?.trim();
    return n != null && n.isNotEmpty ? n.characters.first.toUpperCase() : '?';
  }

  @override
  Widget build(BuildContext context) {
    final url = avatarUrl;
    final resolved = url != null && url.isNotEmpty
        ? (resolveMxc != null && url.startsWith('mxc://')
              ? resolveMxc!(url)
              : url)
        : null;
    // Use the first Unicode scalar value (`runes`), not the first UTF-16
    // code unit (`name![0]`) — a name starting with a non-BMP character
    // (e.g. many emoji) is encoded as a UTF-16 surrogate pair, and slicing
    // by code unit yields one half of that pair: an unpaired surrogate that
    // renders as a broken/incomplete glyph instead of the intended
    // character. `runes.first` returns the whole code point.
    final letter = initialOf(name);
    return CircleAvatar(
      radius: radius,
      // REQ-THEME-013 (FC #727): CircleAvatar always paints a solid
      // `backgroundColor` behind its `backgroundImage` (theme-derived when
      // left null), so any transparent pixels in an avatar PNG showed that
      // fill instead of the real page background. Force it transparent
      // whenever we actually have an image to draw — the letter-fallback
      // case below still gets CircleAvatar's normal themed fill since it has
      // no image to show through.
      backgroundColor: resolved != null ? BCPalette.of(context).transparent : null,
      backgroundImage: resolved != null
          ? _resized(resolved, radius, MediaQuery.of(context).devicePixelRatio)
          : null,
      child: resolved == null
          ? Text(letter, style: TextStyle(fontSize: letterFontSize(radius)))
          : null,
    );
  }
}
