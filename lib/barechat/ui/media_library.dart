// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
// START_MEDIA_LIBRARY
/// purpose: Browse every image/video shared in a room as a grid, instead of
/// scrolling the whole timeline looking for one (REQ-MEDIA-029, issue
/// #2576). Scoped per-room rather than account-wide — BareChat has no
/// cross-room media index, and every real chat client's own "media
/// library" (Element, Telegram, WhatsApp) is per-conversation too, so this
/// matches the concept's usual meaning rather than being a lesser stand-in
/// for it.
///
/// Reuses the exact same media-rendering primitives as the timeline
/// (BCMediaImage for plain-vs-encrypted images, the video poster-frame
/// fields under `info.thumbnail_url`/`info.thumbnail_file`) and the exact
/// same fullscreen viewers ('/bc/image', '/bc/video') tapping a thumbnail
/// opens — nothing here reimplements media rendering, it only re-lays-out
/// events already fetched via the same `getMessages` pagination
/// ChatController itself uses.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/features/media_event_extractors.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

class BCMediaLibrary extends StatefulWidget {
  final String roomId;
  const BCMediaLibrary({super.key, required this.roomId});

  @override
  State<BCMediaLibrary> createState() => _BCMediaLibraryState();
}

class _BCMediaLibraryState extends State<BCMediaLibrary> {
  final BareChatBackend _backend = BareChatBackend.screen();
  final List<BCEvent> _media = [];
  String? _nextToken;
  bool _hasMore = true;
  bool _loadingMore = false;
  bool _initialLoading = true;
  // Raw error text (never itself shown to the user) — localized in build()
  // instead of at the point it's caught, since a fetch failure can happen
  // during initState's fire-and-forget _loadInitial() call, before this
  // widget's first build (and therefore before L10n.of(context) is safe to
  // call — Localizations.of() throws if called before initState finishes).
  String? _errorRaw;
  // REQ-MEDIA-029: the requirement's own <verify> asks for "a searchable
  // list or grid" — filters the already-fetched _media by filename/caption
  // (BCEvent.body), case-insensitively. Client-side only (like the rest of
  // this screen, which has no server-side media index to query), but that
  // still answers "find the photo named X" without scrolling the whole
  // grid.
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    _loadInitial();
    _searchCtrl.addListener(() {
      final q = _searchCtrl.text.trim().toLowerCase();
      if (q != _query) setState(() => _query = q);
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<BCEvent> get _filteredMedia => filterMediaEvents(_media, _query);

  /// A media-sparse room (mostly text, the occasional photo) would show an
  /// empty grid after just one page of history — page ahead a bit up front
  /// so a reasonably active room's first screenful isn't empty just
  /// because the very latest messages happened to be text.
  Future<void> _loadInitial() async {
    await _fetchUntil(minPages: 3, targetCount: 12);
    if (mounted) setState(() => _initialLoading = false);
  }

  Future<void> _fetchUntil({
    required int minPages,
    required int targetCount,
  }) async {
    if (_loadingMore || !_hasMore) return;
    _loadingMore = true;
    var pages = 0;
    // Hard cap on pages-per-call so a room with truly no media (or a slow
    // link) can't turn a single "load more" into an unbounded fetch loop.
    const maxPagesPerCall = 25;
    while (_hasMore &&
        pages < maxPagesPerCall &&
        (pages < minPages || _media.length < targetCount)) {
      try {
        final result = await _backend.getMessages(
          widget.roomId,
          from: _nextToken,
          limit: 50,
        );
        EncryptedMediaCache.noteRoom(
          widget.roomId,
          result.events.map((e) => e.id),
        );
        for (final e in result.events) {
          if (e.messageType == 'm.image' || e.messageType == 'm.video') {
            _media.add(e);
          }
        }
        _hasMore = result.end.isNotEmpty;
        _nextToken = result.end;
      } catch (e) {
        _errorRaw = '$e';
        _hasMore = false;
        break;
      }
      pages++;
      if (mounted) setState(() {});
    }
    _loadingMore = false;
  }

  void _open(BCEvent e) {
    if (e.messageType == 'm.video') {
      final file = mediaFileOf(e);
      context.push(
        '/bc/video',
        extra: {
          if (file == null) 'url': mediaUrlOf(e, _backend.resolveMxc),
          'file': file,
          'jobId': e.id,
          'aspectRatio': mediaAspectRatioOf(e),
        },
      );
    } else {
      final file = mediaFileOf(e);
      context.push(
        '/bc/image',
        extra: {
          if (file == null) 'url': mediaUrlOf(e, _backend.resolveMxc),
          'file': file,
          'hero': 'media-lib-${e.id}',
          'filename': e.body,
        },
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final error = _errorRaw == null
        ? null
        : l10n.mediaLibraryFailedToLoad(_errorRaw!);
    final filtered = _filteredMedia;
    // Once a search is active, "load more" while scrolling to the tail
    // would fetch history that's very likely to be filtered right back
    // out — pagination only makes sense over the unfiltered list.
    final showLoadMoreTile = _query.isEmpty && _hasMore;
    return Scaffold(
      appBar: AppBar(
        title: Semantics(header: true, child: Text(l10n.mediaLibraryTitle)),
        // No point showing a search box before there's anything to search,
        // or when the room genuinely has no media at all.
        bottom: _initialLoading || _media.isEmpty
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(56),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: TextField(
                    controller: _searchCtrl,
                    decoration: InputDecoration(
                      hintText: l10n.mediaLibrarySearchByFileName,
                      prefixIcon: const Icon(Icons.search),
                      isDense: true,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(24),
                      ),
                      // REQ-PLAT-025: the same "clear search" affordance
                      // elsewhere in the app (chat_list.dart, chat_view.dart,
                      // room_settings.dart, room_directory.dart) always
                      // carries a 'Clear search' tooltip — this one didn't.
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.clear),
                              tooltip: l10n.clearSearch,
                              onPressed: _searchCtrl.clear,
                            ),
                    ),
                  ),
                ),
              ),
      ),
      body: _initialLoading
          ? const Center(child: CircularProgressIndicator())
          : _media.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  error ?? l10n.mediaLibraryEmpty,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            )
          : filtered.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  l10n.mediaLibraryNoMatches(_searchCtrl.text.trim()),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            )
          : GridView.builder(
              padding: const EdgeInsets.all(3),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                crossAxisSpacing: 3,
                mainAxisSpacing: 3,
              ),
              itemCount: filtered.length + (showLoadMoreTile ? 1 : 0),
              itemBuilder: (context, i) {
                if (i >= filtered.length) {
                  // Scrolled to the tail with more history available —
                  // fetch the next batch (fire-and-forget; setState
                  // inside _fetchUntil rebuilds this grid as results
                  // arrive).
                  _fetchUntil(minPages: 1, targetCount: _media.length + 12);
                  return const Center(
                    child: Padding(
                      padding: EdgeInsets.all(16),
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  );
                }
                final e = filtered[i];
                final isVideo = e.messageType == 'm.video';
                return _MediaTile(
                  event: e,
                  imageUrl: isVideo
                      ? mediaThumbnailUrlOf(e, _backend.resolveMxc)
                      : mediaUrlOf(e, _backend.resolveMxc),
                  imageFile: isVideo ? mediaThumbnailFileOf(e) : mediaFileOf(e),
                  jobId: isVideo ? '${e.id}:thumb' : e.id,
                  isVideo: isVideo,
                  onTap: () => _open(e),
                );
              },
            ),
    );
  }
}

class _MediaTile extends StatelessWidget {
  final BCEvent event;
  final String? imageUrl;
  final Map<String, dynamic>? imageFile;
  final String jobId;
  final bool isVideo;
  final VoidCallback onTap;

  const _MediaTile({
    required this.event,
    required this.imageUrl,
    required this.imageFile,
    required this.jobId,
    required this.isVideo,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasThumb = imageUrl != null || imageFile != null;
    return InkWell(
      onTap: onTap,
      child: Ink(
        color: theme.colorScheme.surfaceContainerHigh,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (hasThumb)
              BCMediaImage(
                url: imageUrl,
                file: imageFile,
                jobId: jobId,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => Icon(
                  isVideo
                      ? Icons.videocam_outlined
                      : Icons.broken_image_outlined,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            else
              Icon(
                isVideo ? Icons.videocam_outlined : Icons.image_outlined,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            if (isVideo)
              const Positioned(
                right: 4,
                bottom: 4,
                child: Icon(
                  Icons.play_circle_fill,
                  // Fixed on purpose: white glyph over a thumbnail in every theme.
                  color: Color(0xFFFFFFFF),
                  size: 20,
                ),
              ),
            // REQ-MEDIA-029: the requirement's own <verify> explicitly asks
            // for timestamps alongside the grid/list — reuses the exact
            // same locale-aware short-timestamp helper the chat list's
            // "last activity" preview already uses.
            if (event.timestamp != null)
              Positioned(
                left: 4,
                bottom: 4,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    // Fixed on purpose: black scrim with white glyphs over a thumbnail in every theme.
                    color: Color(0x8A000000),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    formatTimestamp(
                      event.originServerTs,
                      Localizations.maybeLocaleOf(context),
                    ),
                    style: const TextStyle(color: Color(0xFFFFFFFF), fontSize: 10),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// END_MEDIA_LIBRARY
