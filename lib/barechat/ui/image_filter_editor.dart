// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
/// purpose: A pre-send image editor — crop, rotate, and a few filter
/// presets (REQ-MEDIA-047, issues #2104/#2218) — pushed from the pending-
/// attachment staging bar (see BCPendingAttachmentBar's onEdit) before an
/// image is actually uploaded/sent.
///
/// A second, independently-built editor exists at image_editor.dart
/// (BCImageEditor, REQ-CHAT-054) — freeform resizable crop + real pixel
/// rotation, no filters, reached from the composer's attach flow rather
/// than the pending-attachment bar. Both requirements ask for essentially
/// the same "edit an image before sending" capability; kept as two
/// separate widgets under separate names rather than picking one to
/// discard or attempting a redesign during a merge — worth unifying later.
///
/// Deliberately pure Flutter (InteractiveViewer + RepaintBoundary capture,
/// RotatedBox, ColorFiltered) rather than a native cropper plugin
/// (image_cropper etc.): those have no Linux/Windows implementation and
/// this app already prefers a pure-Dart fix when one exists over a
/// platform-limited native dependency (see image_orientation.dart's and
/// video_preview.dart's identical tradeoff, made the same way). The crop
/// frame is a fixed square — pinch/pan to choose which square-cropped
/// region of the source image to keep — rather than an arbitrary freeform
/// rectangle, which keeps the capture geometry simple and correct; that's
/// a real, intentional scope limit, not an oversight.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// Result of a completed edit: re-encoded (always PNG — see [BCImageFilterEditor]'s
/// doc comment) bytes ready to replace the original staged attachment.
class EditedImage {
  final Uint8List bytes;
  final String mimeType;
  final String filename;
  const EditedImage(this.bytes, this.mimeType, this.filename);
}

enum _FilterPreset { none, grayscale, sepia, bright }

class BCImageFilterEditor extends StatefulWidget {
  final Uint8List bytes;
  final String filename;
  const BCImageFilterEditor({
    super.key,
    required this.bytes,
    required this.filename,
  });

  @override
  State<BCImageFilterEditor> createState() => _BCImageFilterEditorState();
}

class _BCImageFilterEditorState extends State<BCImageFilterEditor> {
  final GlobalKey _boundaryKey = GlobalKey();
  final TransformationController _transformController =
      TransformationController();
  int _quarterTurns = 0;
  _FilterPreset _filter = _FilterPreset.none;
  bool _saving = false;

  @override
  void dispose() {
    _transformController.dispose();
    super.dispose();
  }

  void _rotate() => setState(() => _quarterTurns = (_quarterTurns + 1) % 4);

  static ColorFilter? _filterFor(_FilterPreset preset) {
    switch (preset) {
      case _FilterPreset.none:
        return null;
      case _FilterPreset.grayscale:
        return const ColorFilter.matrix(<double>[
          0.2126, 0.7152, 0.0722, 0, 0, //
          0.2126, 0.7152, 0.0722, 0, 0, //
          0.2126, 0.7152, 0.0722, 0, 0, //
          0, 0, 0, 1, 0,
        ]);
      case _FilterPreset.sepia:
        return const ColorFilter.matrix(<double>[
          0.393, 0.769, 0.189, 0, 0, //
          0.349, 0.686, 0.168, 0, 0, //
          0.272, 0.534, 0.131, 0, 0, //
          0, 0, 0, 1, 0,
        ]);
      case _FilterPreset.bright:
        return const ColorFilter.matrix(<double>[
          1, 0, 0, 0, 35, //
          0, 1, 0, 0, 35, //
          0, 0, 1, 0, 35, //
          0, 0, 0, 1, 0,
        ]);
    }
  }

  static String _label(_FilterPreset preset, L10n l10n) {
    switch (preset) {
      case _FilterPreset.none:
        return l10n.filterNone;
      case _FilterPreset.grayscale:
        return l10n.filterBlackAndWhite;
      case _FilterPreset.sepia:
        return l10n.filterSepia;
      case _FilterPreset.bright:
        return l10n.filterBright;
    }
  }

  /// Captures exactly what's visible inside the (square, clipped) crop
  /// frame — the rotated + filtered + panned/zoomed composition — as PNG
  /// bytes. PNG rather than re-encoded JPEG because there's no pure-Dart
  /// JPEG *encoder* available (only Skia's decoder, via `dart:ui` —
  /// mirrors image_orientation.dart's identical constraint); the normal
  /// send pipeline's MediaCompressor still runs on the result afterward
  /// since PNG is one of its compressible formats.
  Future<void> _done() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final boundary = _boundaryKey.currentContext?.findRenderObject();
      if (boundary is! RenderRepaintBoundary) {
        if (mounted) Navigator.of(context).pop();
        return;
      }
      // Target a reasonable max output resolution rather than blindly
      // using the device's full pixel ratio: the crop frame is sized to
      // fill the screen, so devicePixelRatio alone (up to 3-4x on many
      // phones) could capture a multi-thousand-pixel image out of what's
      // conceptually just a chat photo attachment.
      const targetMaxDimension = 1600.0;
      final boundarySize = boundary.size;
      final longSide = boundarySize.width > boundarySize.height
          ? boundarySize.width
          : boundarySize.height;
      final dpr = MediaQuery.of(context).devicePixelRatio;
      final pixelRatio = longSide > 0
          ? (targetMaxDimension / longSide).clamp(1.0, dpr)
          : dpr;
      final image = await boundary.toImage(pixelRatio: pixelRatio);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (byteData == null) {
        if (mounted) Navigator.of(context).pop();
        return;
      }
      final bytes = byteData.buffer.asUint8List();
      if (mounted) {
        Navigator.of(
          context,
        ).pop(EditedImage(bytes, 'image/png', _pngName(widget.filename)));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  static String _pngName(String name) {
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    return '$stem.png';
  }

  Widget _preview({required Widget child, required bool interactive}) {
    final composed = ColorFiltered(
      colorFilter:
          _filterFor(_filter) ??
          const ColorFilter.mode(Color(0x00000000), BlendMode.dst),
      child: RotatedBox(quarterTurns: _quarterTurns, child: child),
    );
    return interactive
        ? InteractiveViewer(
            transformationController: _transformController,
            minScale: 0.5,
            maxScale: 5,
            child: composed,
          )
        : composed;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      // Fixed on purpose: the editor judges photo colours on black, so chrome stays black/white in every theme.
      backgroundColor: const Color(0xFF000000),
      appBar: AppBar(
        backgroundColor: const Color(0xFF000000),
        iconTheme: const IconThemeData(color: Color(0xFFFFFFFF)),
        title: Semantics(
          header: true,
          child: Text(
            l10n.editImage,
            style: const TextStyle(color: Color(0xFFFFFFFF)),
          ),
        ),
        actions: [
          IconButton(
            tooltip: l10n.rotate,
            icon: const Icon(
              Icons.rotate_90_degrees_ccw,
              color: Color(0xFFFFFFFF),
            ),
            onPressed: _rotate,
          ),
          IconButton(
            tooltip: l10n.done,
            icon: _saving
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Color(0xFFFFFFFF),
                    ),
                  )
                : const Icon(Icons.check, color: Color(0xFFFFFFFF)),
            onPressed: _saving ? null : _done,
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Center(
              child: AspectRatio(
                aspectRatio: 1,
                child: ClipRect(
                  child: RepaintBoundary(
                    key: _boundaryKey,
                    child: _preview(
                      interactive: true,
                      child: Image.memory(widget.bytes, fit: BoxFit.contain),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Container(
            color: const Color(0xFF000000),
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                for (final preset in _FilterPreset.values)
                  _filterChip(preset, l10n),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // REQ-THEME-019: was a bare `GestureDetector` — reachable by mouse/touch
  // only, invisible to keyboard focus traversal despite being the sole way
  // to change the filter. Same fix as theme_settings.dart's accent/
  // chat-background swatches (see test/barechat/theme_settings_keyboard_test
  // .dart): `Material` + `InkWell` is focusable and Enter/Space-activatable
  // by default, and the outer `Semantics(button: true, ...)` gives a
  // screen reader a real label instead of just the visible caption text.
  Widget _filterChip(_FilterPreset preset, L10n l10n) {
    final selected = _filter == preset;
    final label = _label(preset, l10n);
    return Semantics(
      button: true,
      label: l10n.filterChipSemanticsLabel(label),
      selected: selected,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => setState(() => _filter = preset),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: selected
                          ? const Color(0xFFFFFFFF)
                          : const Color(0x62FFFFFF),
                      width: 2,
                    ),
                  ),
                  child: ClipOval(
                    child: ColorFiltered(
                      colorFilter:
                          _filterFor(preset) ??
                          const ColorFilter.mode(
                            Color(0x00000000),
                            BlendMode.dst,
                          ),
                      child: Image.memory(widget.bytes, fit: BoxFit.cover),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                // Excluded from semantics: without this, Text's own default
                // semantics label would merge into the outer Semantics
                // node's label (Flutter merges unless a descendant is its
                // own boundary), turning the clean "$label filter" a screen
                // reader announces into a duplicated "$label filter\n$label"
                // — the caption is already fully covered by that label.
                ExcludeSemantics(
                  child: Text(
                    label,
                    style: const TextStyle(
                      color: Color(0xFFFFFFFF),
                      fontSize: 11,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
