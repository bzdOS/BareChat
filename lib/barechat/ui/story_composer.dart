// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
/// purpose: "Post a story" composer (REQ-CHAT-016, REQ-MISC-018) — pick a
/// photo or video, add an optional caption (which doubles as the overlay
/// text drawn on the story itself), drag to position that overlay, then
/// upload. Stories are ephemeral photo/video posts with a viewer list; this
/// file owns the *authoring* side only — the story bar/feed and the
/// full-screen viewer are separate, parallel-built pieces (stories_bar.dart,
/// story_viewer.dart).
///
/// No reference implementation exists for any of this: upstream FluffyChat
/// removed Stories from its own codebase years ago (the related upstream
/// issues — FC #258/#265/#267/#268/#269/#270/#272/#274/#275/#276/#287/#520 —
/// have been stale since 2023), so this is an original design rather than a
/// port.
///
/// ── Backend contract ────────────────────────────────────────────────
/// `BareChatBackend` exposes:
///   `Future<String?> ensureStoryRoom()`
///   `Future<String?> postStory(String roomId, List<int> data, String mimeType, String storyMediaMsgtype, {String? filename, String overlayText, double overlayDx, double overlayDy})`
/// `overlayDx`/`overlayDy` of -1.0 are the sentinel for "no position set"
/// (the FFI is a plain C ABI with no `Option<f64>`). [StoryPoster]/
/// [_LiveStoryPoster] below is a small seam over that singleton (reached via
/// a dynamic call, since `BareChatBackend` has a private constructor and
/// can't be subclassed/faked directly) that makes the composer's Post flow
/// unit-testable without a live backend — see
/// test/barechat/story_composer_test.dart.
///
/// `overlayText` reuses the exact `||spoiler||` marker convention already
/// implemented in ui/utils.dart's `parseSpoilers` — same as the regular
/// message composer's text field, just typed directly, no dedicated
/// spoiler-toggle UI (the regular composer's `BCInputBar` doesn't have one
/// either, so this doesn't invent one just for stories).
///
/// ── Scope ───────────────────────────────────────────────────────────
/// Photo *and* video stories are both supported. Video preview reuses
/// features/video_thumbnailer.dart's `extractVideoThumbnail` for a poster
/// frame; on platforms/environments where that plugin isn't available
/// (desktop, web) it fails soft to null and this screen falls back to a
/// plain placeholder — the drag-to-position math doesn't depend on a decoded
/// thumbnail either way. `extractVideoThumbnailOverride` exists so widget
/// tests can skip the real plugin call outright: in a `testWidgets` sandbox
/// (unlike a plain `test()`, see video_thumbnailer_test.dart) its unanswered
/// platform channel doesn't fail soft — it just never resolves.
///
/// ── Gating ──────────────────────────────────────────────────────────
/// REQ-MISC-018/FC #287: the whole entry point is gated on
/// `AppState().boolOf(SettingKeys.storiesEnabled)`, not just this screen — see
/// wherever this page is pushed from (chat_list.dart's app bar, at the time
/// this was written — stories_bar.dart's own `onAddStory` slot once it's
/// embedded, per that file's sibling-agent doc comment). This screen also
/// gates itself (renders a "disabled" placeholder instead of the picker) so
/// a direct push while the setting is off still can't post one.
import 'dart:typed_data';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/features/video_thumbnailer.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show StoryComposerIds, StoryComposerKeys;

/// Converts a drag/tap's local position within a preview box of [boxSize]
/// into normalized 0.0–1.0 coordinates, top-left anchored, clamped to the
/// box bounds — the exact convention `postStory`'s `overlayDx`/`overlayDy`
/// and the story viewer share (see this file's top doc comment). A pure
/// function so the conversion math is unit-testable on its own, without a
/// widget/RenderBox in play.
Offset normalizedOverlayPosition(Offset localPosition, Size boxSize) {
  if (boxSize.width <= 0 || boxSize.height <= 0) return const Offset(0.5, 0.5);
  final dx = (localPosition.dx / boxSize.width).clamp(0.0, 1.0);
  final dy = (localPosition.dy / boxSize.height).clamp(0.0, 1.0);
  return Offset(dx, dy);
}

/// Thin seam over `BareChatBackend`'s story-posting API — see this file's
/// top doc comment for why this exists instead of a direct static call.
abstract class StoryPoster {
  Future<String?> ensureStoryRoom();
  Future<String?> postStory(
    String roomId,
    List<int> bytes,
    String mimeType,
    String storyMediaMsgtype, {
    String? filename,
    String overlayText = '',
    double overlayDx = -1.0,
    double overlayDy = -1.0,
  });
}

class _LiveStoryPoster implements StoryPoster {
  _LiveStoryPoster(this._facade);

  final BareChatBackend _facade;

  @override
  Future<String?> ensureStoryRoom() async {
    final dynamic backend = _facade;
    final result = await backend.ensureStoryRoom();
    return result as String?;
  }

  @override
  Future<String?> postStory(
    String roomId,
    List<int> bytes,
    String mimeType,
    String storyMediaMsgtype, {
    String? filename,
    String overlayText = '',
    double overlayDx = -1.0,
    double overlayDy = -1.0,
  }) async {
    final dynamic backend = _facade;
    final result = await backend.postStory(
      roomId,
      bytes,
      mimeType,
      storyMediaMsgtype,
      filename: filename,
      overlayText: overlayText,
      overlayDx: overlayDx,
      overlayDy: overlayDy,
    );
    return result as String?;
  }
}

/// "Post a story" screen. Pass [poster]/[pickImageOverride]/[pickVideoOverride]
/// in tests to avoid a live backend or a real platform picker channel;
/// production callers should leave all three null (their real defaults —
/// [_LiveStoryPoster] and `ImagePicker()` — kick in).
class StoryComposerPage extends StatefulWidget {
  final StoryPoster? poster;
  final Future<XFile?> Function(ImageSource source)? pickImageOverride;
  final Future<XFile?> Function(ImageSource source)? pickVideoOverride;
  // Overridable in tests: video_thumbnail's platform channel has no handler
  // registered in a `testWidgets` sandbox and — unlike a plain `test()`, see
  // test/barechat/video_thumbnailer_test.dart — the call never resolves
  // there instead of failing soft, so tests inject this to skip the real
  // plugin entirely rather than depending on that timing.
  final Future<VideoThumbnailResult?> Function(String videoPath)?
  extractVideoThumbnailOverride;

  const StoryComposerPage({
    super.key,
    this.poster,
    this.pickImageOverride,
    this.pickVideoOverride,
    this.extractVideoThumbnailOverride,
  });

  @override
  State<StoryComposerPage> createState() => _StoryComposerPageState();
}

class _StoryComposerPageState extends State<StoryComposerPage> {
  final BareChatBackend _backend = BareChatBackend.screen();
  late final StoryPoster _poster = widget.poster ?? _LiveStoryPoster(_backend);
  late final Future<XFile?> Function(ImageSource) _pickImage =
      widget.pickImageOverride ??
      ((source) => ImagePicker().pickImage(source: source));
  late final Future<XFile?> Function(ImageSource) _pickVideo =
      widget.pickVideoOverride ??
      ((source) => ImagePicker().pickVideo(source: source));
  late final Future<VideoThumbnailResult?> Function(String)
  _extractVideoThumbnail =
      widget.extractVideoThumbnailOverride ?? extractVideoThumbnail;

  final TextEditingController _captionController = TextEditingController();
  final GlobalKey _previewKey = GlobalKey();

  Uint8List? _bytes;
  String? _mimeType;
  String? _filename;
  String _storyMediaMsgtype = 'm.image';
  VideoThumbnailResult? _videoThumbnail;

  // -1.0 sentinel (see this file's top doc comment): no explicit position
  // chosen yet — the caption still renders (at a sensible default spot, see
  // _buildPreview) so the user can see roughly what they're placing, but
  // nothing is sent to postStory until an actual drag/tap sets these.
  double _overlayDx = -1.0;
  double _overlayDy = -1.0;

  bool _posting = false;
  String? _error;

  @override
  void dispose() {
    _captionController.dispose();
    super.dispose();
  }

  bool get _hasMedia =>
      _bytes != null && _mimeType != null && _filename != null;

  /// REQ-MEDIA-052: on a desktop platform with no registered camera
  /// delegate (real Linux/Windows builds), `ImagePicker().pickImage(source:
  /// ImageSource.camera)` is guaranteed to throw a `StateError`, not just
  /// possibly fail. Checked here (not through [_pickImage]/
  /// [widget.pickImageOverride], which tests replace with a fake that
  /// never touches the real platform instance) so "Take Photo" simply isn't
  /// offered where it's known in advance it cannot work — same "check
  /// before offering" precedent as `ShareIntentHandler.isSupported`/
  /// `GalleryIntegration.isSupported`.
  bool get _cameraSupported =>
      ImagePicker().supportsImageSource(ImageSource.camera);

  Future<void> _pickMedia({
    required bool isVideo,
    required ImageSource source,
  }) async {
    XFile? xFile;
    try {
      xFile = isVideo ? await _pickVideo(source) : await _pickImage(source);
    } catch (e) {
      // REQ-MEDIA-052: if "Take Photo" is kept and the real pick still
      // fails for some other reason (belt and braces alongside the
      // `_cameraSupported` gate on the button itself), report it via this
      // screen's own existing `_error`/error-colored Text convention
      // instead of letting the exception propagate unhandled.
      if (mounted) setState(() => _error = friendlyError(e, L10n.of(context)));
      return;
    }
    if (xFile == null || !mounted) return;
    final picked = xFile;
    final bytes = await picked.readAsBytes();
    final mimeType =
        mimeTypeFromExtension(picked.name) ??
        (isVideo ? 'video/mp4' : 'image/jpeg');
    VideoThumbnailResult? thumb;
    if (isVideo) {
      thumb = await _extractVideoThumbnail(picked.path);
    }
    if (!mounted) return;
    setState(() {
      _bytes = bytes;
      _mimeType = mimeType;
      _filename = picked.name;
      _storyMediaMsgtype = isVideo ? 'm.video' : 'm.image';
      _videoThumbnail = thumb;
      _overlayDx = -1.0;
      _overlayDy = -1.0;
      _error = null;
    });
  }

  void _updateOverlayPosition(Offset globalPosition) {
    final box = _previewKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final local = box.globalToLocal(globalPosition);
    final normalized = normalizedOverlayPosition(local, box.size);
    setState(() {
      _overlayDx = normalized.dx;
      _overlayDy = normalized.dy;
    });
  }

  Future<void> _post() async {
    final bytes = _bytes;
    final mimeType = _mimeType;
    final filename = _filename;
    if (bytes == null || mimeType == null || filename == null) return;
    final l10n = L10n.of(context);
    setState(() {
      _posting = true;
      _error = null;
    });
    try {
      final roomId = await _poster.ensureStoryRoom();
      if (roomId == null) {
        throw Exception(l10n.couldNotPrepareStoryRoom);
      }
      final eventId = await _poster.postStory(
        roomId,
        bytes,
        mimeType,
        _storyMediaMsgtype,
        filename: filename,
        overlayText: _captionController.text,
        overlayDx: _overlayDx,
        overlayDy: _overlayDy,
      );
      if (eventId == null) {
        throw Exception(l10n.failedToPostStory);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.storyPosted)));
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = friendlyError(e, L10n.of(context)));
    } finally {
      if (mounted) setState(() => _posting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = AppState().boolOf(SettingKeys.storiesEnabled);
    return Scaffold(
      appBar: AppBar(
        title: Semantics(header: true, child: Text(L10n.of(context).newStory)),
      ),
      body: !enabled
          ? _buildDisabled(context)
          : (_hasMedia ? _buildPreview(context) : _buildPicker(context)),
    );
  }

  Widget _buildDisabled(BuildContext context) {
    final l10n = L10n.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.auto_stories_outlined,
              size: 64,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 16),
            Text(l10n.storiesAreTurnedOff, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text(
              l10n.enableStoriesInSettingsToPost,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPicker(BuildContext context) {
    final l10n = L10n.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.auto_stories,
              size: 64,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(height: 16),
            Text(l10n.sharePhotoOrVideoToStory, textAlign: TextAlign.center),
            const SizedBox(height: 24),
            if (_cameraSupported) ...[
              withSemanticsId(StoryComposerIds.storyPickCamera, FilledButton.icon(
                key: StoryComposerKeys.storyPickCamera,
                icon: const Icon(Icons.camera_alt),
                label: Text(l10n.takePhoto),
                onPressed: () =>
                    _pickMedia(isVideo: false, source: ImageSource.camera),
              )),
              const SizedBox(height: 8),
            ],
            withSemanticsId(StoryComposerIds.storyPickPhoto, OutlinedButton.icon(
              key: StoryComposerKeys.storyPickPhoto,
              icon: const Icon(Icons.photo_library),
              label: Text(l10n.choosePhoto),
              onPressed: () =>
                  _pickMedia(isVideo: false, source: ImageSource.gallery),
            )),
            const SizedBox(height: 8),
            withSemanticsId(StoryComposerIds.storyPickVideo, OutlinedButton.icon(
              key: StoryComposerKeys.storyPickVideo,
              icon: const Icon(Icons.videocam),
              label: Text(l10n.chooseVideo),
              onPressed: () =>
                  _pickMedia(isVideo: true, source: ImageSource.gallery),
            )),
          ],
        ),
      ),
    );
  }

  Widget _buildVideoPlaceholder(BuildContext context) {
    final thumb = _videoThumbnail;
    if (thumb != null) {
      return Image.memory(thumb.bytes, fit: BoxFit.contain);
    }
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.videocam, color: Color(0xB3FFFFFF), size: 64),
          const SizedBox(height: 8),
          Text(
            L10n.of(context).videoReadyToPost,
            style: const TextStyle(color: Color(0xB3FFFFFF)),
          ),
        ],
      ),
    );
  }

  Widget _buildPreview(BuildContext context) {
    final l10n = L10n.of(context);
    // Sentinel not yet overridden by a drag/tap: show the caption near the
    // bottom, a reasonable default that matches typical story-caption
    // placement — but this is display-only, nothing is sent to postStory
    // until the user actually repositions it (see _updateOverlayPosition).
    final displayDx = _overlayDx < 0 ? 0.5 : _overlayDx;
    final displayDy = _overlayDy < 0 ? 0.82 : _overlayDy;
    final caption = _captionController.text;
    return Column(
      children: [
        Expanded(
          // REQ-THEME-019: deliberately NOT converted — both callbacks
          // here (`onPanUpdate` and `onTapDown`) exist only to read a
          // pointer *position* (`details.globalPosition`) and place the
          // caption overlay wherever the user touched/dragged, exactly
          // like image_editor.dart's crop-rectangle drag surface. There is
          // no discrete "activate" action to give InkWell's Enter/Space
          // handling (which only ever calls a plain `onTap` with no
          // position), and no single fixed target to make Tab-focusable —
          // the whole point is that any point in this whole preview area
          // is a valid drop target. See REQ-THEME-019.
          child: withSemanticsId(StoryComposerIds.storyPreviewGesture, GestureDetector(
            key: StoryComposerKeys.storyPreviewGesture,
            onPanUpdate: (details) =>
                _updateOverlayPosition(details.globalPosition),
            onTapDown: (details) =>
                _updateOverlayPosition(details.globalPosition),
            child: Container(
              key: _previewKey,
              width: double.infinity,
              // Fixed on purpose: camera/media preview on black with white overlays in every theme.
              color: Color(0xFF000000),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (_storyMediaMsgtype == 'm.image')
                    Image.memory(_bytes!, fit: BoxFit.contain)
                  else
                    _buildVideoPlaceholder(context),
                  if (caption.trim().isNotEmpty)
                    Align(
                      alignment: Alignment(
                        displayDx * 2 - 1,
                        displayDy * 2 - 1,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Text.rich(
                          TextSpan(
                            children: parseSpoilers(
                              caption,
                              const TextStyle(
                                color: Color(0xFFFFFFFF),
                                fontSize: 18,
                                fontWeight: FontWeight.w600,
                                shadows: [
                                  Shadow(blurRadius: 4, color: Color(0xFF000000)),
                                ],
                              ),
                            ),
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          )),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        Padding(
          padding: const EdgeInsets.all(8),
          child: withSemanticsId(StoryComposerIds.storyCaptionField, TextField(
            key: StoryComposerKeys.storyCaptionField,
            controller: _captionController,
            maxLines: 2,
            decoration: InputDecoration(
              hintText: l10n.addCaptionSpoilerHint,
              border: const OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
          )),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Row(
            children: [
              withSemanticsId(StoryComposerIds.storyChangeMedia, TextButton(
                key: StoryComposerKeys.storyChangeMedia,
                onPressed: _posting
                    ? null
                    : () => setState(() {
                        _bytes = null;
                        _mimeType = null;
                        _filename = null;
                        _videoThumbnail = null;
                      }),
                child: Text(l10n.changeMedia),
              )),
              const Spacer(),
              withSemanticsId(StoryComposerIds.storyPostButton, FilledButton(
                key: StoryComposerKeys.storyPostButton,
                onPressed: _posting ? null : _post,
                child: _posting
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Color(0xFFFFFFFF),
                        ),
                      )
                    : Text(l10n.postAction),
              )),
            ],
          ),
        ),
      ],
    );
  }
}
