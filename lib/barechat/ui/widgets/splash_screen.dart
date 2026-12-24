// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_SPLASH_SCREEN
/// purpose: What the window shows while the app starts (#3312: never a black
/// window). The first frame waits for nothing: no text, so no font is looked
/// up; no app theme; no animation, so that work on the window's thread between
/// this frame and the app's own delays no frame. A start that lasts longer
/// than [BCSplashScreen.slowAfter] gets a spinner and a line saying so.
/// input: themeMode, oledMode — the persisted theme choice.
/// END_SPLASH_SCREEN
library;

import 'dart:async';

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:flutter/material.dart';

class BCSplashScreen extends StatefulWidget {
  static const Duration slowAfter = Duration(milliseconds: 1500);

  final ThemeMode themeMode;
  final bool oledMode;
  const BCSplashScreen({
    super.key,
    this.themeMode = ThemeMode.system,
    this.oledMode = false,
  });

  @override
  State<BCSplashScreen> createState() => _BCSplashScreenState();
}

class _BCSplashScreenState extends State<BCSplashScreen> {
  Timer? _timer;
  bool _slow = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer(BCSplashScreen.slowAfter, () {
      setState(() => _slow = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = switch (widget.themeMode) {
      ThemeMode.dark => true,
      ThemeMode.light => false,
      ThemeMode.system =>
        View.of(context).platformDispatcher.platformBrightness ==
            Brightness.dark,
    };
    final palette = dark ? BCTokens.dark : BCTokens.light;
    return ColoredBox(
      color: dark && widget.oledMode ? const Color(0xFF000000) : palette.bg,
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CustomPaint(
                size: const Size.square(64),
                painter: _Bubble(palette.acc),
              ),
              if (_slow) ...[
                const SizedBox(height: 32),
                CircularProgressIndicator(
                  valueColor: AlwaysStoppedAnimation<Color>(palette.acc),
                ),
                const SizedBox(height: 16),
                Text(
                  'Starting BareChat...',
                  style: TextStyle(
                    fontFamily: BCTokens.fontText,
                    fontSize: 13,
                    color: palette.ink,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// The chat bubble, drawn: an icon would be a glyph of a font to load.
class _Bubble extends CustomPainter {
  final Color color;
  const _Bubble(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    final w = size.width, h = size.height;
    canvas.drawRRect(
      RRect.fromLTRBR(0, 0, w, h * 0.8, Radius.circular(w * 0.12)),
      paint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(w * 0.1, h * 0.75)
        ..lineTo(w * 0.1, h)
        ..lineTo(w * 0.4, h * 0.75)
        ..close(),
      paint,
    );
  }

  @override
  bool shouldRepaint(_Bubble old) => old.color != color;
}
