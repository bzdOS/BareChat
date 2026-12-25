// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:math' as math;

import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/features/image_download.dart';
import 'package:barechat/barechat/features/motion_prefs.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

class _Image extends StatefulWidget {
  final String? url;
  final Map<String, dynamic>? file;
  const _Image(this.url, this.file);
  @override
  _ImageState createState() => _ImageState();
}

class _ImageState extends State<_Image> {
  bool _loading = true;
  bool _errored = false;

  @override
  Widget build(BuildContext context) {
    if (_errored) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const BCIcon(BCIcons.imageOff, size: 48, color: Color(0x8AFFFFFF)),
            const SizedBox(height: 8),
            Text(
              Localizations.of<L10n>(context, L10n)?.imagePreviewFailedToLoad ??
                  '',
              style: const TextStyle(color: Color(0x8AFFFFFF)),
            ),
          ],
        ),
      );
    }
    return Stack(
      alignment: Alignment.center,
      children: [
        if (_loading) const CircularProgressIndicator(color: Color(0xFFFFFFFF)),
        BCMediaImage(
          url: widget.url,
          file: widget.file,
          // Any attachment reaching the fullscreen viewer already has a
          // stable event id baked into its hero tag / mxc id — the file's
          // own mxc id is unique enough as a job id here.
          jobId: widget.file?['url']?.toString(),
          fit: BoxFit.contain,
          loadingBuilder: (ctx, child, progress) {
            if (progress == null) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) setState(() => _loading = false);
              });
            }
            return child;
          },
          errorBuilder: (_, _, _) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) setState(() => _errored = true);
            });
            return const SizedBox.shrink();
          },
        ),
      ],
    );
  }
}

class BCImagePreview extends StatefulWidget {
  /// Exactly one of [imageUrl]/[imageFile] is expected — see
  /// BCMessageBubble.imageFile's doc comment for the plain-vs-encrypted split.
  final String? imageUrl;
  final Map<String, dynamic>? imageFile;
  final String? heroTag;
  // FC #1717: the original filename (e.g. the event's body), when known, so
  // a save from this viewer uses it (with saveLocalFileToDisk's
  // stem-incrementing on collision) instead of a generic timestamp name.
  final String? filename;
  // REQ-CHAT-026 (#665/#1559/#2242): "Double-tap a landscape image IN THE
  // TIMELINE and verify zoom-in animation" — a double-tap on the small
  // inline thumbnail (message_bubble.dart's _ImageContent) has nowhere to
  // "zoom" in place, so it opens this viewer (same as a single tap) but
  // with this set, which triggers an immediate animated zoom-in right
  // after opening — the same [_handleDoubleTap] zoom-toggle a double-tap
  // inside this viewer itself now also triggers.
  final bool initialZoom;
  const BCImagePreview({
    super.key,
    this.imageUrl,
    this.imageFile,
    this.heroTag,
    this.filename,
    this.initialZoom = false,
  });

  @override
  State<BCImagePreview> createState() => _BCImagePreviewState();
}

class _BCImagePreviewState extends State<BCImagePreview>
    with SingleTickerProviderStateMixin {
  bool _saving = false;
  int _rotation = 0;
  double _scale = 1.0;
  Size _viewportSize = Size.zero;
  Matrix4Tween? _zoomTween;
  late final TransformationController _transformationController;
  late final AnimationController _zoomAnimation;

  @override
  void initState() {
    super.initState();
    _transformationController = TransformationController()
      ..addListener(_onTransformChanged);
    _zoomAnimation = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
    )..addListener(_onZoomChanged);
    if (widget.initialZoom) {
      // Wait for the first frame so `_viewportSize` (set from the
      // LayoutBuilder in build(), used as the zoom's focal point) is
      // populated before animating — matches how the toolbar zoom
      // buttons/_handleDoubleTap already center on it.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _handleDoubleTap();
      });
    }
  }

  @override
  void dispose() {
    _transformationController.dispose();
    _zoomAnimation.dispose();
    super.dispose();
  }

  void _onTransformChanged() {
    if (!mounted) return;
    setState(() {
      _scale = _transformationController.value.getMaxScaleOnAxis();
    });
  }

  void _onZoomChanged() {
    final tween = _zoomTween;
    if (tween == null) return;
    _transformationController.value = tween.lerp(_zoomAnimation.value)!;
  }

  void _zoomBy(double factor) {
    final targetScale = (_scale * factor).clamp(0.5, 4.0);
    if (targetScale == _scale) return;
    final focalPoint = Offset(
      _viewportSize.width / 2,
      _viewportSize.height / 2,
    );
    final scaleMatrix = Matrix4.identity()
      ..translateByDouble(focalPoint.dx, focalPoint.dy, 0.0, 1.0)
      ..scaleByDouble(targetScale / _scale, targetScale / _scale, 1.0, 1.0)
      ..translateByDouble(-focalPoint.dx, -focalPoint.dy, 0.0, 1.0);
    _zoomTween = Matrix4Tween(
      begin: _transformationController.value.clone(),
      end: _transformationController.value.clone()..multiply(scaleMatrix),
    );
    // REQ-PLAT-038: the zoom in/out buttons animate the transform over
    // 200ms by default — when the system asks for reduced motion, jump
    // straight to the target zoom level instead (skip the
    // AnimationController run entirely rather than merely shortening it).
    if (reduceMotionOf(context)) {
      _transformationController.value = _zoomTween!.end!;
    } else {
      _zoomAnimation.forward(from: 0);
    }
  }

  // REQ-CHAT-026: double-tap threshold/target for the toggle below — real
  // apps (Instagram/Telegram/etc.) use a "double-tap zooms in" convention;
  // 2.5x lands comfortably inside the existing 0.5-4.0 InteractiveViewer
  // range from a fresh 1.0x, and toggling back to exactly 1.0x (rather than
  // just "smaller") gives a predictable, repeatable double-tap/double-tap
  // in/out cycle instead of drifting.
  static const double _doubleTapScale = 2.5;
  Offset? _lastDoubleTapPosition;

  void _handleDoubleTapDown(TapDownDetails details) {
    _lastDoubleTapPosition = details.localPosition;
  }

  /// REQ-CHAT-026 (#665/#1559/#2242): "Double-tap a landscape image ... and
  /// verify zoom-in animation" — previously the only zoom animation trigger
  /// was the +/- toolbar buttons (see [_zoomBy] above); there was no
  /// onDoubleTap anywhere in this viewer at all. Zooms in, centered on the
  /// double-tap point, from a resting (~1.0x) view; double-tapping again
  /// while zoomed in resets back to 1.0x — the common "toggle" convention.
  void _handleDoubleTap() {
    final focalPoint =
        _lastDoubleTapPosition ??
        Offset(_viewportSize.width / 2, _viewportSize.height / 2);
    final Matrix4 end;
    if (_scale > 1.05) {
      // Already zoomed in (from either this gesture or the toolbar
      // buttons/pinch) — reset to the identity transform instead of
      // zooming in further, so repeated double-taps toggle predictably.
      end = Matrix4.identity();
    } else {
      final scaleMatrix = Matrix4.identity()
        ..translateByDouble(focalPoint.dx, focalPoint.dy, 0.0, 1.0)
        ..scaleByDouble(_doubleTapScale, _doubleTapScale, 1.0, 1.0)
        ..translateByDouble(-focalPoint.dx, -focalPoint.dy, 0.0, 1.0);
      end = _transformationController.value.clone()..multiply(scaleMatrix);
    }
    _zoomTween = Matrix4Tween(
      begin: _transformationController.value.clone(),
      end: end,
    );
    _zoomAnimation.forward(from: 0);
  }

  void _rotateImage() {
    setState(() => _rotation = (_rotation + 90) % 360);
  }

  String? get _title {
    final url = widget.imageUrl;
    if (url == null) return null;
    final uri = Uri.tryParse(url);
    if (uri == null) return null;
    final basename = uri.pathSegments.isEmpty ? '' : uri.pathSegments.last;
    return basename.isEmpty ? null : basename;
  }

  Future<void> _copyUrl() async {
    final url = widget.imageUrl;
    // An encrypted attachment has no meaningful plaintext URL to copy — the
    // https link points at ciphertext on the media repo.
    await Clipboard.setData(ClipboardData(text: url ?? ''));
    if (!mounted) return;
    final l10n = L10n.of(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          url != null
              ? l10n.imagePreviewUrlCopied
              : l10n.imagePreviewNoUrlToCopy,
        ),
      ),
    );
  }

  // FC #2403: save the previewed image to disk.
  Future<void> _saveImage() async {
    setState(() => _saving = true);
    try {
      final file = widget.imageFile;
      final String path;
      if (file != null) {
        final decryptedPath = await EncryptedMediaCache.resolve(
          widget.heroTag ?? file['url']?.toString() ?? '',
          file,
        );
        if (decryptedPath == null) throw Exception('decrypt failed');
        path = await saveLocalFileToDisk(
          decryptedPath,
          suggestedName: widget.filename,
        );
      } else {
        path = await saveImageToDisk(widget.imageUrl!);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).imagePreviewSavedTo(path))),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(L10n.of(context).imagePreviewFailedToSave('$e')),
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // `Localizations.of<L10n>` rather than `L10n.of(context)`: the generated
    // `L10n` uses deferred loading (l10n.yaml's `use-deferred-loading: true`,
    // every locale including English), so on a freshly-mounted tree the
    // delegate has not resolved on the very first frame and `L10n.of` — which
    // force-unwraps — throws exactly then. Same reasoning and same pattern as
    // lib/barechat/ui/widgets/message_bubble.dart:252. The English fallbacks
    // below are only ever reached on that first frame or in a widget test
    // whose harness registers no delegate; in the app they are dead text.
    final l10n = Localizations.of<L10n>(context, L10n);
    return Scaffold(
      // Fixed on purpose: full-screen image viewer, black backdrop and white controls in every theme.
      backgroundColor: const Color(0xFF000000),
      appBar: AppBar(
        backgroundColor: const Color(0xFF000000),
        iconTheme: const IconThemeData(color: Color(0xFFFFFFFF)),
        elevation: 0,
        title: _title != null
            ? Semantics(
                header: true,
                child: Text(
                  _title!,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Color(0xFFFFFFFF)),
                ),
              )
            : null,
        actions: [
          IconButton(
            tooltip: l10n?.rotate ?? 'Rotate',
            onPressed: _rotateImage,
            icon: const Icon(Icons.rotate_right_outlined, color: Color(0xFFFFFFFF)),
          ),
          IconButton(
            tooltip: l10n?.imagePreviewZoomOut ?? 'Zoom out',
            onPressed: _scale > 0.5 ? () => _zoomBy(0.9) : null,
            icon: const Icon(Icons.zoom_out_outlined, color: Color(0xFFFFFFFF)),
          ),
          IconButton(
            tooltip: l10n?.imagePreviewZoomIn ?? 'Zoom in',
            onPressed: _scale < 4.0 ? () => _zoomBy(1.1) : null,
            icon: const Icon(Icons.zoom_in_outlined, color: Color(0xFFFFFFFF)),
          ),
          IconButton(
            tooltip: l10n?.imagePreviewCopyUrl ?? 'Copy URL',
            onPressed: _copyUrl,
            icon: const BCIcon(BCIcons.copy, color: Color(0xFFFFFFFF)),
          ),
          IconButton(
            tooltip: l10n?.imagePreviewSaveImage ?? 'Save image',
            onPressed: _saving ? null : _saveImage,
            icon: _saving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Color(0xFFFFFFFF),
                    ),
                  )
                : const BCIcon(BCIcons.download, color: Color(0xFFFFFFFF)),
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          _viewportSize = constraints.biggest;
          // FC #79: tapping anywhere in the viewer's background (i.e. any
          // plain tap that isn't part of a pinch/pan gesture — InteractiveViewer's
          // own ScaleGestureRecognizer claims the arena as soon as the pointer
          // moves beyond touch-slop, so this never fights with zoom/pan)
          // closes the viewer, matching desktop viewers where the image
          // itself often doesn't fill the whole window and the dark margin
          // around it previously had no tap target at all.
          //
          // REQ-THEME-019: deliberately NOT converted this pass. Two
          // reasons together, either one alone would have been converted
          // like the other sites in this sweep: (1) this `onTap` is a
          // background-tap-to-close convenience that does the exact SAME
          // thing as the AppBar's own default back button just above
          // (auto-added by Scaffold/AppBar since this route can pop) —
          // that back button is already a real, Tab-reachable, Enter/
          // Space-activatable close action, the same "already covered by
          // another focusable affordance" reasoning room_settings.dart's
          // marked-unread-pill precedent used. (2) Unlike a normal tap
          // target, this GestureDetector is layered directly over an
          // `InteractiveViewer` and also owns `onDoubleTapDown`/
          // `onDoubleTap` (zoom), i.e. it's a full gesture-arena combo
          // (single tap / double tap / pinch-and-pan all arbitrated
          // together), the same shape as story_viewer.dart's own
          // documented exception — wrapping it in InkWell risks disturbing
          // that arbitration for no behavioral gain, since the one truly
          // load-bearing keyboard path (closing the viewer) already exists
          // via the back button. See REQ-THEME-019.
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => Navigator.of(context).maybePop(),
            // REQ-CHAT-026: double-tap-to-zoom (see _handleDoubleTap). Safe
            // to add alongside the single-tap-to-close above — Flutter's
            // DoubleTapGestureRecognizer already disambiguates a genuine
            // double-tap from a single tap (a short wait before the single
            // tap fires, standard behavior any time both are wired on the
            // same detector), and InteractiveViewer has no double-tap
            // handling of its own to conflict with.
            onDoubleTapDown: _handleDoubleTapDown,
            onDoubleTap: _handleDoubleTap,
            child: Stack(
              fit: StackFit.expand,
              children: [
                InteractiveViewer(
                  transformationController: _transformationController,
                  minScale: 0.5,
                  maxScale: 4.0,
                  child: Transform.rotate(
                    angle: _rotation * math.pi / 180,
                    child: widget.heroTag != null
                        ? Hero(
                            tag: widget.heroTag!,
                            child: _Image(widget.imageUrl, widget.imageFile),
                          )
                        : _Image(widget.imageUrl, widget.imageFile),
                  ),
                ),
                Positioned(
                  left: 12,
                  bottom: 12,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Color(0x8A000000),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      '${(_scale * 100).round()}%',
                      style: const TextStyle(
                        color: Color(0xFFFFFFFF),
                        fontSize: 12,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
