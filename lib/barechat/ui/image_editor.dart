// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// purpose: REQ-CHAT-054 — a lightweight pre-send image editor: crop and
///   rotate a picked image before it's uploaded/sent, built on
///   [features/image_editor_ops.dart]'s `dart:ui`-based pixel operations
///   (no extra image-editing package dependency). Pushed as a full screen
///   from the composer's attach flow; pops with the edited PNG bytes, or
///   null if the user chose to send the original unedited.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:barechat/barechat/features/image_editor_ops.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';

class BCImageEditor extends StatefulWidget {
  final Uint8List bytes;
  const BCImageEditor({super.key, required this.bytes});

  @override
  State<BCImageEditor> createState() => _BCImageEditorState();
}

class _BCImageEditorState extends State<BCImageEditor> {
  late Uint8List _bytes;
  ui.Image? _image;
  bool _busy = false;
  bool _cropping = false;
  bool _edited = false;
  ui.Rect? _cropRect;

  @override
  void initState() {
    super.initState();
    _bytes = widget.bytes;
    _decode();
  }

  Future<void> _decode() async {
    final img = await decodeImage(_bytes);
    if (mounted) setState(() => _image = img);
  }

  Future<void> _rotate() async {
    final img = _image;
    if (img == null || _busy) return;
    setState(() => _busy = true);
    try {
      final rotated = await rotateImage90(img);
      final bytes = await encodeImagePng(rotated);
      if (!mounted) return;
      setState(() {
        _image = rotated;
        _bytes = bytes;
        _cropping = false;
        _cropRect = null;
        _edited = true;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _startCrop() {
    final img = _image;
    if (img == null) return;
    final w = img.width.toDouble();
    final h = img.height.toDouble();
    setState(() {
      _cropping = true;
      _cropRect = ui.Rect.fromLTWH(w * 0.1, h * 0.1, w * 0.8, h * 0.8);
    });
  }

  void _cancelCrop() {
    setState(() {
      _cropping = false;
      _cropRect = null;
    });
  }

  Future<void> _applyCrop() async {
    final img = _image;
    final rect = _cropRect;
    if (img == null || rect == null || _busy) return;
    setState(() => _busy = true);
    try {
      final cropped = await cropImage(img, rect);
      final bytes = await encodeImagePng(cropped);
      if (!mounted) return;
      setState(() {
        _image = cropped;
        _bytes = bytes;
        _cropping = false;
        _cropRect = null;
        _edited = true;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirm() async {
    if (_cropping && _cropRect != null) {
      await _applyCrop();
      if (!mounted) return;
    }
    Navigator.pop(context, _bytes);
  }

  @override
  Widget build(BuildContext context) {
    final img = _image;
    final l10n = L10n.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Semantics(header: true, child: Text(l10n.editImage)),
        actions: [
          Tooltip(
            message: l10n.rotate90Degrees,
            child: IconButton(
              icon: const Icon(Icons.rotate_right),
              onPressed: (_busy || img == null) ? null : _rotate,
            ),
          ),
          Tooltip(
            message: _cropping ? l10n.cancelCrop : l10n.crop,
            child: IconButton(
              icon: Icon(_cropping ? Icons.crop_free : Icons.crop),
              onPressed: _busy || img == null
                  ? null
                  : (_cropping ? _cancelCrop : _startCrop),
            ),
          ),
        ],
      ),
      body: Center(
        child: img == null
            ? const CircularProgressIndicator()
            : _cropping && _cropRect != null
            ? _CropView(
                image: img,
                rect: _cropRect!,
                onRectChanged: (r) => setState(() => _cropRect = r),
              )
            : Image.memory(_bytes, fit: BoxFit.contain),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy ? null : () => Navigator.pop(context, null),
                  child: Text(
                    _edited ? l10n.discardEditsAndSendOriginal : l10n.sendAsIs,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: (_busy || img == null) ? null : _confirm,
                  child: Text(
                    _cropping ? l10n.applyCropAndSend : l10n.sendEdited,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

enum _Corner { topLeft, topRight, bottomLeft, bottomRight }

/// Displays [image] scaled to fit, with a draggable/resizable crop rectangle
/// overlay. [rect] and the value passed to [onRectChanged] are always in the
/// image's own pixel coordinates — this widget handles the display-scale
/// conversion internally so callers never see widget-local coordinates.
class _CropView extends StatelessWidget {
  static const double _handleSize = 28;
  static const double _minCropSize = 24;

  final ui.Image image;
  final ui.Rect rect;
  final ValueChanged<ui.Rect> onRectChanged;
  const _CropView({
    required this.image,
    required this.rect,
    required this.onRectChanged,
  });

  @override
  Widget build(BuildContext context) {
    final aspect = image.width / image.height;
    return LayoutBuilder(
      builder: (context, constraints) {
        var w = constraints.maxWidth;
        var h = w / aspect;
        if (h > constraints.maxHeight) {
          h = constraints.maxHeight;
          w = h * aspect;
        }
        final scale = w / image.width;
        final displayRect = ui.Rect.fromLTWH(
          rect.left * scale,
          rect.top * scale,
          rect.width * scale,
          rect.height * scale,
        );
        return Center(
          child: SizedBox(
            width: w,
            height: h,
            child: Stack(
              children: [
                RawImage(image: image, width: w, height: h, fit: BoxFit.fill),
                Positioned.fill(
                  child: CustomPaint(painter: _CropOverlayPainter(displayRect)),
                ),
                Positioned(
                  left: displayRect.left,
                  top: displayRect.top,
                  width: displayRect.width,
                  height: displayRect.height,
                  // REQ-THEME-019: deliberately NOT converted — this is a
                  // raw `onPanUpdate`-only drag handle (move the whole crop
                  // rectangle), with no `onTap` at all. InkWell's keyboard
                  // Enter/Space activation only ever calls `onTap`, and
                  // wrapping a continuous drag surface in InkWell wouldn't
                  // give it one — there is no discrete "activate" semantics
                  // to attach, only a two-dimensional continuous position
                  // that a mouse/touch drag reports incrementally via
                  // `DragUpdateDetails.delta`. Same reasoning as the four
                  // corner-resize handles in `_cornerHandle` below. See
                  // requirements/audit/ui_theme.xml's REQ-THEME-019 entry.
                  child: GestureDetector(
                    onPanUpdate: (d) {
                      final maxLeft = image.width - rect.width;
                      final maxTop = image.height - rect.height;
                      final nl = (rect.left + d.delta.dx / scale).clamp(
                        0.0,
                        maxLeft < 0 ? 0.0 : maxLeft,
                      );
                      final nt = (rect.top + d.delta.dy / scale).clamp(
                        0.0,
                        maxTop < 0 ? 0.0 : maxTop,
                      );
                      onRectChanged(
                        ui.Rect.fromLTWH(nl, nt, rect.width, rect.height),
                      );
                    },
                    child: Container(
                      decoration: BoxDecoration(
                        // Fixed on purpose: white crop handles and black scrim over the photo being edited.
                        border: Border.all(color: Colors.white, width: 2),
                      ),
                    ),
                  ),
                ),
                for (final corner in _Corner.values)
                  _cornerHandle(corner, displayRect, scale),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _cornerHandle(_Corner corner, ui.Rect displayRect, double scale) {
    late double left, top;
    switch (corner) {
      case _Corner.topLeft:
        left = displayRect.left;
        top = displayRect.top;
      case _Corner.topRight:
        left = displayRect.right;
        top = displayRect.top;
      case _Corner.bottomLeft:
        left = displayRect.left;
        top = displayRect.bottom;
      case _Corner.bottomRight:
        left = displayRect.right;
        top = displayRect.bottom;
    }
    return Positioned(
      left: left - _handleSize / 2,
      top: top - _handleSize / 2,
      width: _handleSize,
      height: _handleSize,
      // REQ-THEME-019: deliberately NOT converted — same reasoning as the
      // crop-rectangle drag surface above: a raw `onPanUpdate`-only resize
      // handle with no `onTap`, so there is no discrete activation for
      // InkWell's Enter/Space handling to invoke. See
      // requirements/audit/ui_theme.xml's REQ-THEME-019 entry.
      child: GestureDetector(
        onPanUpdate: (d) => _dragCorner(corner, d, scale),
        child: Container(
          decoration: BoxDecoration(
            color: Colors.white,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.black26),
          ),
        ),
      ),
    );
  }

  void _dragCorner(_Corner corner, DragUpdateDetails d, double scale) {
    final dx = d.delta.dx / scale;
    final dy = d.delta.dy / scale;
    final w = image.width.toDouble();
    final h = image.height.toDouble();
    ui.Rect next;
    switch (corner) {
      case _Corner.topLeft:
        next = ui.Rect.fromLTRB(
          (rect.left + dx).clamp(0.0, rect.right - _minCropSize),
          (rect.top + dy).clamp(0.0, rect.bottom - _minCropSize),
          rect.right,
          rect.bottom,
        );
      case _Corner.topRight:
        next = ui.Rect.fromLTRB(
          rect.left,
          (rect.top + dy).clamp(0.0, rect.bottom - _minCropSize),
          (rect.right + dx).clamp(rect.left + _minCropSize, w),
          rect.bottom,
        );
      case _Corner.bottomLeft:
        next = ui.Rect.fromLTRB(
          (rect.left + dx).clamp(0.0, rect.right - _minCropSize),
          rect.top,
          rect.right,
          (rect.bottom + dy).clamp(rect.top + _minCropSize, h),
        );
      case _Corner.bottomRight:
        next = ui.Rect.fromLTRB(
          rect.left,
          rect.top,
          (rect.right + dx).clamp(rect.left + _minCropSize, w),
          (rect.bottom + dy).clamp(rect.top + _minCropSize, h),
        );
    }
    onRectChanged(next);
  }
}

/// Dims everything outside the current crop rectangle.
class _CropOverlayPainter extends CustomPainter {
  final ui.Rect cropRect;
  _CropOverlayPainter(this.cropRect);

  @override
  void paint(ui.Canvas canvas, ui.Size size) {
    final full = ui.Path()..addRect(ui.Offset.zero & size);
    final hole = ui.Path()..addRect(cropRect);
    final dimmed = ui.Path.combine(ui.PathOperation.difference, full, hole);
    canvas.drawPath(
      dimmed,
      ui.Paint()..color = Colors.black.withValues(alpha: 0.55),
    );
    canvas.drawRect(
      cropRect,
      ui.Paint()
        ..color = Colors.white
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(covariant _CropOverlayPainter oldDelegate) =>
      oldDelegate.cropRect != cropRect;
}
