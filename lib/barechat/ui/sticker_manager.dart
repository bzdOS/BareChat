// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_STICKER_MANAGER
/// purpose: Sticker pack import/management (#3163, #3164, #2658, #1725)
// END_STICKER_MANAGER
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:barechat/barechat/ui/widgets/bc_hover_tip.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/stickers.dart';
import 'package:barechat/barechat/features/onnx_runtime_fetch.dart';
import 'package:barechat/barechat/features/sticker_background_removal.dart';
import 'package:barechat/barechat/generated/import_pack.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show StickerManagerIds;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/dialogs.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

class BCStickerManager extends StatefulWidget {
  final void Function(String mxcUrl)? onSend;
  final String? roomId;

  /// REQ-EMOJI-021 test/DI seam — defaults to [defaultBusyBackgroundRemover]
  /// (the real, plugin-backed ML subject-segmentation call, itself a
  /// no-op on a platform this pass couldn't build-verify — see
  /// sticker_background_removal.dart's `isBusyBackgroundRemovalSupported`).
  /// A test overrides this with a fake so the "busy background gets
  /// removed" behavior can be verified without the real native plugin,
  /// which has no fake/mock seam of its own.
  final BusyBackgroundRemover busyBackgroundRemover;

  const BCStickerManager({
    super.key,
    this.onSend,
    this.roomId,
    this.busyBackgroundRemover = defaultBusyBackgroundRemover,
  });
  @override
  State<BCStickerManager> createState() => _BCStickerManagerState();
}

class _BCStickerManagerState extends State<BCStickerManager> {
  final BareChatBackend _facade = BareChatBackend.screen();
  final ImportPackMachine _sm = ImportPackMachine();

  /// REQ-EMOJI-004 (#3163/#3164/#1725): every sticker across every
  /// imported pack, flattened — a computed view over AppState's real,
  /// persisted, named-and-orderable packs (see AppState.importedPacks'
  /// doc comment) rather than this widget's own now-removed ephemeral
  /// field, so imports survive closing/reopening this picker and app
  /// restarts, and a manage-packs dialog (see [_showManagePacks]) has
  /// real per-pack names/order to operate on.
  List<Map<String, String>> get _stickers =>
      AppState().importedPacks.expand((p) => p.stickers).toList();
  List<String> _recent = [];
  List<String> _saved = [];
  bool _imported = false;

  bool get _importing =>
      _sm.state == ImportPackState.importing ||
      _sm.state == ImportPackState.picking;

  @override
  void initState() {
    super.initState();
    _recent = AppState().recentStickers;
    _saved = AppState().savedStickers;
    AppState().addListener(_onApp);
    _loadRoomEmoji();
  }

  void _onApp() {
    if (!mounted) return;
    setState(() {
      _recent = AppState().recentStickers;
      _saved = AppState().savedStickers;
    });
  }

  void _addRecent(String url) {
    AppState().addRecentSticker(url);
    setState(() => _recent = AppState().recentStickers);
  }

  /// REQ-EMOJI-014: remove one sticker from the persistent "Saved"
  /// collection (surfaced here so users can curate what they saved, not
  /// just add to it).
  Future<void> _removeSaved(String url) async {
    final l10n = L10n.of(context);
    final confirmed = await confirmDialog(
      context,
      title: l10n.removeSavedStickerTitle,
      message: l10n.removeSavedStickerMessage,
      confirmLabel: l10n.remove,
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await AppState().removeSavedSticker(url);
  }

  /// REQ-EMOJI-016: long-press menu for a room-pack emoji — send it, or
  /// (a real, wired-up affordance, not read-only display) delete it from
  /// the pack for everyone in the room.
  Future<void> _showEmojiOptions(Sticker emoji) async {
    final l10n = L10n.of(context);
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.send_outlined),
              title: Text(l10n.send),
              onTap: () => Navigator.pop(ctx, 'send'),
            ),
            ListTile(
              leading: Icon(
                Icons.delete_outline,
                color: Theme.of(ctx).colorScheme.error,
              ),
              title: Text(
                l10n.deleteFromPack,
                style: TextStyle(color: Theme.of(ctx).colorScheme.error),
              ),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'send') {
      if (widget.onSend != null) {
        _addRecent(emoji.url);
        widget.onSend!(emoji.url);
        _showSentSnack();
        Navigator.pop(context);
      }
      return;
    }
    if (choice == 'delete') await _deleteEmoji(emoji);
  }

  Future<void> _deleteEmoji(Sticker emoji) async {
    final l10n = L10n.of(context);
    final confirmed = await confirmDialog(
      context,
      title: l10n.deleteThisEmojiTitle,
      message: l10n.deleteThisEmojiMessage,
      confirmLabel: l10n.delete,
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    try {
      final backend = _facade;
      final service = StickerService(backend.backend);
      await service.deleteSticker(emoji.roomId, emoji.id);
      if (!mounted) return;
      // Apply the same removal to this screen's own copy of the data
      // rather than immediately re-fetching from the server: the Matrix
      // SDK's local room-state cache is only refreshed by the client's
      // own ongoing sync loop, not optimistically by the state-event send
      // that just succeeded — an immediate re-fetch here can misleadingly
      // read back the *pre*-deletion content for a few seconds until the
      // next sync tick, showing the just-deleted emoji as if it hadn't
      // actually gone (confirmed live against a real homeserver while
      // building this). The send already awaited a real success response
      // from the server, so updating the local view to match is accurate,
      // not a guess — and the next real sync independently agrees (see
      // tool/e2e_server_check.dart's "bob's independent fresh sync"
      // check), which is what actually proves the deletion sticks.
      setState(() {
        _roomEmoji = _roomEmoji
            .where((s) => !(s.roomId == emoji.roomId && s.id == emoji.id))
            .toList();
        _roomPacks = _roomPacks
            .map(
              (p) => p.id != emoji.roomId
                  ? p
                  : StickerPack(
                      id: p.id,
                      name: p.name,
                      stickers: p.stickers
                          .where((s) => s.id != emoji.id)
                          .toList(),
                    ),
            )
            .where((p) => p.stickers.isNotEmpty)
            .toList();
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(L10n.of(context).emojiDeletedFromPack),
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(L10n.of(context).failedToDeleteEmoji(e.toString())),
        ),
      );
    }
  }

  String _stickerName(String url) {
    for (final pack in AppState().importedPacks) {
      for (final st in pack.stickers) {
        if (st['url'] == url && (st['name'] ?? '').isNotEmpty)
          return st['name']!;
      }
    }
    return '';
  }

  // REQ-THEME-019: every sticker/emoji grid tile below used a bare
  // GestureDetector — reachable by mouse/touch only, invisible to keyboard
  // focus traversal, with no screen-reader label (a sighted user only ever
  // sees an unlabeled thumbnail image). Same fix as theme_settings.dart's
  // swatches: Material + InkWell is focusable and Enter/Space-activatable
  // by default (InkWell forwards to the same tap/long-press recognizers a
  // GestureDetector would use, so onLongPress keeps working unchanged), and
  // the outer Semantics(button: true, label: ...) gives a screen reader a
  // real label.
  Widget _accessibleStickerTile({
    required String label,
    required Widget child,
    VoidCallback? onTap,
    VoidCallback? onLongPress,
  }) {
    return Semantics(
      identifier: StickerManagerIds.stickerTile,
      button: true,
      label: label,
      child: Material(
        color: BCPalette.of(context).transparent,
        child: InkWell(onTap: onTap, onLongPress: onLongPress, child: child),
      ),
    );
  }

  void _showSentSnack() {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(L10n.of(context).stickerSent),
          duration: const Duration(milliseconds: 1500),
        ),
      );
  }

  @override
  void dispose() {
    AppState().removeListener(_onApp);
    super.dispose();
  }

  List<Sticker> _roomEmoji = [];
  List<StickerPack> _roomPacks = [];
  String _query = '';

  List<Sticker> get _filteredEmoji => _query.isEmpty
      ? _roomEmoji
      : _roomEmoji.where((e) => e.id.contains(_query)).toList();

  Future<void> _loadRoomEmoji() async {
    try {
      final backend = _facade;
      final rooms = backend.rooms
          .where((r) => r.membership == BCMembership.join)
          .map((r) => r.id)
          .toList();
      final service = StickerService(backend.backend);
      await service.loadPacks(rooms);
      if (mounted) {
        setState(() {
          _roomPacks = service.packs;
          _roomEmoji = service.packs.expand((p) => p.stickers).toList();
        });
      }
    } catch (e) {
      // Previously this failed completely silently: the screen just showed
      // the "no room stickers" empty state, indistinguishable from a room
      // that genuinely has none — the user had no way to tell a load
      // failure from a real, verified empty result.
      debugPrint('BCStickerManager: failed to load room emoji packs: $e');
      // A failure here can happen before this State's own build() has ever
      // run (e.g. called straight from initState() with no real await in
      // between) — showing a SnackBar that early crashes with "inherited
      // widget accessed before initState() completed", so this is
      // deliberately deferred to the next frame rather than shown inline.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              L10n.of(context).failedToLoadRoomStickersMessage(e.toString()),
            ),
          ),
        );
      });
    }
  }

  /// REQ-EMOJI-004 (#3163): "Attempt to import a pack with a duplicate
  /// name; dialog offers Replace or Skip All options" — returns 'replace',
  /// 'skip', or null (dialog dismissed, e.g. back button/tap-outside;
  /// treated the same as Skip by the caller: never silently overwrites).
  Future<String?> _duplicatePackNameDialog(String name) {
    final l10n = L10n.of(context);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.packNameAlreadyUsedTitle),
        content: Text(l10n.packNameAlreadyUsedMessage(name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'skip'),
            child: Text(l10n.skipAll),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'replace'),
            child: Text(l10n.replace),
          ),
        ],
      ),
    );
  }

  /// REQ-EMOJI-004 + REQ-EMOJI-021: "Upload a photo with a solid or busy
  /// background as a new sticker; verify the app applies automatic
  /// background removal before saving it to the pack" — asked once per
  /// pack import (not silently applied to every import) because even the
  /// real ML pass (REQ-EMOJI-021) can occasionally clip into a subject on
  /// a genuinely ambiguous photo, so it stays an explicit opt-in rather
  /// than a default-on mutation of the user's own images (same "ask,
  /// don't silently transform" spirit as [_duplicatePackNameDialog] just
  /// above). Returns false if the dialog is dismissed without a choice,
  /// same as every other cancel-shaped path in this flow.
  Future<bool> _backgroundRemovalDialog() async {
    final choice = await showDialog<bool>(
      context: context,
      builder: (ctx) => const BCBackgroundRemovalDialog(),
    );
    return choice ?? false;
  }

  /// The zip route: a .zip whose png/gif/webp/jpg/jpeg entries become the pack.
  Future<void> _importPack() async {
    setState(() => _imported = false);
    _sm.dispatch(ImportPackEvent.start);
    // REQ-MEDIA-051: same failure-vs-cancel handling as chat_view.dart's
    // file picker — see pickFilesOrShowError's doc comment (ui/utils.dart).
    final result = await pickFilesOrShowError(
      context,
      type: FileType.custom,
      allowedExtensions: ['zip'],
      // file_picker's non-web backends load the bytes only on request; without
      // this file.bytes is null and the import stops at bytesMissing (same
      // as chat_view.dart's pickers, REQ-MEDIA-030).
      withData: true,
    );
    if (!mounted) return;
    if (result == null || result.files.isEmpty) {
      setState(() => _sm.dispatch(ImportPackEvent.cancel));
      return;
    }
    final file = result.files.first;
    if (file.bytes == null) {
      setState(() => _sm.dispatch(ImportPackEvent.bytesMissing));
      return;
    }
    await _importImages(
      defaultName: file.name.replaceAll(
        RegExp(r'\.zip$', caseSensitive: false),
        '',
      ),
      // Decoded after the name / duplicate / background questions, inside the
      // import's own try: a corrupt zip is an "import failed" snackbar.
      entries: () => [
        for (final entry in ZipDecoder().decodeBytes(file.bytes!))
          if (entry.isFile) (entry.name, entry.content as List<int>),
      ],
    );
  }

  /// The photo route: the user's own JPEG/PNG photos become stickers, one
  /// sticker per photo, in a pack the user names.
  Future<void> _importPhotos() async {
    setState(() => _imported = false);
    _sm.dispatch(ImportPackEvent.start);
    final result = await pickFilesOrShowError(
      context,
      type: FileType.image,
      allowMultiple: true,
      // Without withData file.bytes is null on the non-web backends.
      withData: true,
    );
    if (!mounted) return;
    if (result == null || result.files.isEmpty) {
      setState(() => _sm.dispatch(ImportPackEvent.cancel));
      return;
    }
    if (result.files.any((f) => f.bytes == null)) {
      setState(() => _sm.dispatch(ImportPackEvent.bytesMissing));
      return;
    }
    await _importImages(
      defaultName: L10n.of(context).myStickersPackName,
      entries: () => [for (final f in result.files) (f.name, f.bytes!)],
    );
  }

  static String? _stickerMime(String name) {
    final n = name.toLowerCase();
    if (n.endsWith('.png')) return 'image/png';
    if (n.endsWith('.gif')) return 'image/gif';
    if (n.endsWith('.webp')) return 'image/webp';
    if (n.endsWith('.jpg') || n.endsWith('.jpeg')) return 'image/jpeg';
    return null;
  }

  /// The part both routes share: name the pack, duplicate check, background
  /// removal question, upload every png/gif/webp/jpg/jpeg entry (extensions
  /// in any case), save the pack, report. [entries] yields (filename, bytes).
  Future<void> _importImages({
    required String defaultName,
    required List<(String, List<int>)> Function() entries,
  }) async {
    // REQ-EMOJI-004: name the pack up front (defaults to the .zip's own
    // filename, but fully editable — including to a non-Latin name, this
    // is a plain TextField with no charset filtering) so duplicate-name
    // detection/Replace-Skip All and later reordering (see
    // [_showManagePacks]) have a real, persisted identity to operate on —
    // previously imported stickers were never even grouped into named
    // packs at all.
    final l10n = L10n.of(context);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => BCInputDialog(
        title: l10n.nameThisStickerPack,
        label: l10n.packNameLabel,
        initialValue: defaultName,
      ),
    );
    if (!mounted || name == null || name.trim().isEmpty) {
      setState(() => _sm.dispatch(ImportPackEvent.cancel));
      return;
    }
    final packName = name.trim();

    if (AppState().hasImportedPackNamed(packName)) {
      final choice = await _duplicatePackNameDialog(packName);
      if (!mounted || choice != 'replace') {
        setState(() => _sm.dispatch(ImportPackEvent.cancel));
        return;
      }
    }

    final removeBackgrounds = await _backgroundRemovalDialog();
    if (!mounted) return;
    OnnxRuntimeProvisioner.instance.resetFailure();

    _sm.dispatch(ImportPackEvent.picked);
    setState(() {});
    try {
      final backend = _facade;
      final newStickers = <Map<String, String>>[];
      for (final (entryName, entryData) in entries()) {
        var mime = _stickerMime(entryName) ?? '';
        if (mime.isEmpty) continue;
        var data = entryData;
        var filename = entryName;
        // REQ-EMOJI-004/REQ-EMOJI-021: gif is animated — a per-frame
        // flood fill (or ML pass) would risk breaking the animation, so
        // background removal only ever applies to the static png/webp/jpeg
        // entries, same as the app's own per-import opt-in describes
        // ("stickers", not "animations").
        if (removeBackgrounds && mime != 'image/gif') {
          try {
            data = await removeBackgroundAutomatically(
              Uint8List.fromList(data),
              busyBackgroundRemover: widget.busyBackgroundRemover,
            );
            mime = 'image/png';
            filename =
                '${entryName.replaceAll(RegExp(r'\.(png|webp|jpe?g)$', caseSensitive: false), '')}.png';
          } catch (_) {
            // A single image's decode/processing hiccup must never fail
            // the whole pack import — fall back to its original bytes.
          }
        }
        final mxcUrl = await backend.uploadMedia(
          data,
          mime,
          filename: filename,
        );
        if (mxcUrl != null) newStickers.add({'name': filename, 'url': mxcUrl});
      }
      final imported = newStickers.length;
      if (imported > 0) {
        // replaceIfExists: true is safe unconditionally here — we've
        // already gated on hasImportedPackNamed/the Replace-Skip All
        // choice above, so reaching this point with a genuine duplicate
        // name only happens when the user explicitly chose Replace.
        await AppState().addImportedPack(
          ImportedStickerPack(name: packName, stickers: newStickers),
          replaceIfExists: true,
        );
      }
      if (mounted) {
        _sm.dispatch(
          imported > 0 ? ImportPackEvent.succeeded : ImportPackEvent.failed,
        );
        setState(() => _imported = imported > 0);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              imported > 0
                  ? l10n.importedStickersIntoPack(imported, packName)
                  : l10n.noImportableFilesFound,
            ),
          ),
        );
        final ort = OnnxRuntimeProvisioner.instance;
        if (removeBackgrounds && ort.failure != null) {
          // The ML runtime could not be fetched (offline, cancelled, bad
          // hash): the plain-background pass above still ran.
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                ort.failureWasCancel
                    ? l10n.onnxRuntimeDownloadCancelled
                    : l10n.onnxRuntimeDownloadFailed,
              ),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        _sm.dispatch(ImportPackEvent.failed);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.importFailedMessage(e.toString()))),
        );
      }
    }
    setState(() => _sm.dispatch(ImportPackEvent.reset));
  }

  /// REQ-EMOJI-004: "Rearrange pack order in settings; changes persist".
  void _showManagePacks() {
    showDialog<void>(
      context: context,
      builder: (ctx) => const BCManagePacksDialog(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Semantics(
          header: true,
          child: Text(
            _recent.length + _saved.length + _roomEmoji.length > 0
                ? l10n.stickersTitleCount(
                    _recent.length + _saved.length + _roomEmoji.length,
                  )
                : l10n.stickers,
          ),
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(32),
          child: Padding(
            padding: const EdgeInsets.only(bottom: 8, left: 16, right: 16),
            child: Text(
              l10n.importZipHint,
              style: TextStyle(
                fontSize: 11,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
        actions: [
          if (AppState().importedPacks.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.reorder),
              tooltip: l10n.manageImportedPacksTooltip,
              onPressed: _showManagePacks,
            ),
          if (_importing)
            const Padding(
              padding: EdgeInsets.all(16),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else
            Semantics(
              identifier: StickerManagerIds.importPack,
              child: IconButton(
                icon: const Icon(Icons.add),
                tooltip: l10n.importStickerPackTooltip,
                onPressed: _importPack,
              ),
            ),
          if (!_importing)
            // the text is the LABEL of the one actionable node (as chat_input's attach button): AT-SPI names a node
            // from its label, and a tooltip-only IconButton reached the Linux reader with no name
            Semantics(
              identifier: StickerManagerIds.importPhotos,
              button: true,
              label: l10n.importPhotosTooltip,
              tooltip: l10n.importPhotosTooltip,
              excludeSemantics: true,
              onTap: _importPhotos,
              child: BCHoverTip(
                message: l10n.importPhotosTooltip,
                child: IconButton(
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  onPressed: _importPhotos,
                ),
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          const _OnnxRuntimeDownloadBar(),
          if (_sm.state == ImportPackState.importing)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    l10n.importingStickerPackEllipsis,
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
              ),
            )
          else if (_sm.state == ImportPackState.error)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    l10n.importFailedLabel,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.error,
                    ),
                  ),
                ],
              ),
            )
          else if (_imported)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.check_circle_outline,
                    size: 16,
                    color: BCPalette.of(context).acc,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    l10n.packImportedSuccessfully,
                    style: TextStyle(fontSize: 12, color: BCPalette.of(context).acc),
                  ),
                ],
              ),
            ),
          // REQ-PLAT-033 (tablet layout follow-up sweep): this header block
          // (the "no packs yet" card below, when shown, plus the search-field
          // block further down) sits in a plain Column alongside an Expanded
          // sticker grid, with no scrollable fallback of its own — so its
          // total height is never allowed to shrink, only the grid is. With
          // BCStickerManager shown at its real presentation size (a modal
          // bottom sheet sized to 75% of the screen height — see
          // sticker_picker_presentation_test.dart), that combination produced
          // a real, reproducible vertical RenderFlex overflow in the
          // all-empty state (no recents/saved/packs/room emoji) at a
          // short-and-wide tablet-landscape viewport (1024x600 — the more
          // cramped end of Android's own tablet size range this ID covers).
          // Traced it to several near-duplicate caption lines independently
          // added by separate commits with no awareness of each other (see
          // git log -S on e.g. "Stickers are stored locally." / "Stickers are
          // searchable." for the distinct commits each one came from) plus
          // slightly generous padding — trimmed both below and in the
          // search-field block further down, closing the overflow at normal
          // (1.0x) text scale. Residual, honestly-disclosed gap: stacking a
          // large accessibility text-scale factor (e.g. 1.3x) on top of the
          // same short viewport can still reopen a smaller overflow here —
          // confirmed empirically, not fixed this pass. A real structural fix
          // (making this header degrade to scrolling internally, without
          // permanently shrinking the grid's normal share the way a naive
          // Flexible/SingleChildScrollView swap would) needs a bigger,
          // sliver-based restructuring of this whole build() than this pass's
          // scope covers safely — see this ID's audit gap for the fuller
          // writeup.
          if (_roomEmoji.isEmpty) ...[
            Card(
              margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Row(
                  children: [
                    Icon(
                      Icons.collections_bookmark_outlined,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l10n.stickerPacksLabel,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(l10n.noStickerPacksYet),
                          const SizedBox(height: 2),
                          Text(
                            l10n.importZipToCreateOne,
                            style: TextStyle(
                              fontSize: 11,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            // REQ-PLAT-033: used to also carry a near-duplicate "Stickers are
            // stored locally." line right below this one — see the doc
            // comment above this whole block for why it was removed.
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
              child: Text(
                l10n.stickerPacksStoredLocally,
                style: TextStyle(
                  fontSize: 11,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
          Padding(
            // REQ-PLAT-033: top inset tightened from 8 to 4 — see the doc
            // comment above the "no packs yet" card above for why.
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Tooltip(
                  message: l10n.findAStickerTooltip,
                  child: TextField(
                    onChanged: (v) => setState(() => _query = v),
                    decoration: InputDecoration(
                      hintText: l10n.searchStickersHint,
                      isDense: true,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(
                          color: theme.colorScheme.outlineVariant,
                        ),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                // REQ-PLAT-033: used to also carry a near-duplicate "Stickers
                // are searchable." line right above this one, and (below) a
                // third line, "Long-press a sticker to preview it." — see the
                // doc comment above the "no packs yet" card above for why
                // both were removed.
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Text(
                    l10n.searchByEmojiOrName,
                    style: TextStyle(
                      fontSize: 11,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: _query.isNotEmpty
                ? _filteredEmoji.isEmpty
                      ? Center(
                          child: Text(
                            l10n.noStickersFound,
                            style: TextStyle(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        )
                      : GridView.builder(
                          padding: const EdgeInsets.all(8),
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 4,
                              ),
                          itemCount: _filteredEmoji.length,
                          itemBuilder: (ctx, i) {
                            final emoji = _filteredEmoji[i];
                            final url = emoji.url;
                            return _accessibleStickerTile(
                              label: l10n.stickerLabelNamed(emoji.id),
                              onTap: widget.onSend != null
                                  ? () {
                                      _addRecent(url);
                                      widget.onSend!(url);
                                      _showSentSnack();
                                      Navigator.pop(context);
                                    }
                                  : null,
                              onLongPress: () => _showEmojiOptions(emoji),
                              child: Padding(
                                padding: const EdgeInsets.all(4),
                                child: url.isNotEmpty
                                    ? Image.network(
                                        url,
                                        fit: BoxFit.contain,
                                        errorBuilder: (_, _, _) =>
                                            const Icon(Icons.broken_image),
                                      )
                                    : const Icon(Icons.broken_image),
                              ),
                            );
                          },
                        )
                : _recent.isEmpty &&
                      _saved.isEmpty &&
                      _roomEmoji.isEmpty &&
                      _stickers.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.auto_awesome,
                          size: 64,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: 16),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 24),
                          child: Text(
                            l10n.noStickersYetHint,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          alignment: WrapAlignment.center,
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            Tooltip(
                              message: l10n.addAStickerPackTooltip,
                              child: FilledButton.tonal(
                                onPressed: _importing ? null : _importPack,
                                child: _importing
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : Text(l10n.importFromZip),
                              ),
                            ),
                            Tooltip(
                              message: l10n.importPhotosTooltip,
                              child: FilledButton.tonal(
                                onPressed: _importing ? null : _importPhotos,
                                child: Text(l10n.importFromPhotos),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  )
                : Column(
                    children: [
                      if (_recent.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                          child: Row(
                            children: [
                              Icon(
                                Icons.history,
                                size: 14,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 4),
                              Tooltip(
                                message: l10n.recentlyUsedStickersTooltip,
                                child: Text(
                                  l10n.recentlyUsedCount(_recent.length),
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              const Spacer(),
                              if (_recent.length > 1)
                                IconButton(
                                  icon: const Icon(
                                    Icons.delete_outline,
                                    size: 18,
                                  ),
                                  tooltip:
                                      l10n.clearRecentlyUsedStickersTooltip,
                                  onPressed: () async {
                                    final confirmed = await confirmDialog(
                                      context,
                                      title: l10n.clearRecentStickersTitle,
                                      message: l10n.clearRecentStickersMessage,
                                      confirmLabel: l10n.clear,
                                      destructive: true,
                                    );
                                    if (!confirmed || !mounted) return;
                                    await AppState().clearRecentStickers();
                                    setState(() => _recent = []);
                                  },
                                ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 0, 8, 0),
                          child: Text(
                            l10n.swipeUpToSend,
                            style: TextStyle(
                              fontSize: 11,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        if (_recent.length >= 24)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(8, 0, 8, 0),
                            child: Text(
                              l10n.showingMostRecent24,
                              style: TextStyle(
                                fontSize: 11,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 0, 8, 0),
                          child: Text(
                            l10n.recentStickersPersist,
                            style: TextStyle(
                              fontSize: 11,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        SizedBox(
                          height: 64,
                          child: ListView(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            children: _recent.map((url) {
                              final name = _stickerName(url);
                              final message = name.isNotEmpty
                                  ? l10n.sendStickerNamed(name)
                                  : l10n.sendSticker;
                              return Semantics(
                                button: true,
                                label: message,
                                child: Tooltip(
                                  message: message,
                                  child: Material(
                                    color: BCPalette.of(context).transparent,
                                    child: InkWell(
                                      onTap: () {
                                        widget.onSend?.call(url);
                                        _showSentSnack();
                                        Navigator.pop(context);
                                      },
                                      // Incidental fix (REQ-THEME-019): this was
                                      // the only one of the three sticker
                                      // lists/grids in this file with no
                                      // `errorBuilder` — a stale/expired recent-
                                      // sticker URL would fall through to
                                      // Flutter's default red error box (whose
                                      // exception text also merges into the
                                      // Semantics label above, corrupting the
                                      // screen-reader announcement) instead of
                                      // the same graceful broken-image icon the
                                      // saved-stickers and room-emoji grids
                                      // already show.
                                      child: Padding(
                                        padding: const EdgeInsets.all(4),
                                        child: Image.network(
                                          url,
                                          fit: BoxFit.contain,
                                          errorBuilder: (_, _, _) =>
                                              const Icon(Icons.broken_image),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                        const Divider(height: 8),
                      ],
                      if (_saved.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                          child: Row(
                            children: [
                              Icon(
                                Icons.bookmark_outline,
                                size: 14,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 4),
                              Tooltip(
                                message: l10n.savedStickersTooltip,
                                child: Text(
                                  l10n.savedCount(_saved.length),
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              const Spacer(),
                              IconButton(
                                icon: const Icon(
                                  Icons.delete_outline,
                                  size: 18,
                                ),
                                tooltip: l10n.clearSavedStickersTooltip,
                                onPressed: () async {
                                  final confirmed = await confirmDialog(
                                    context,
                                    title: l10n.clearSavedStickersTitle,
                                    message: l10n.clearSavedStickersMessage,
                                    confirmLabel: l10n.clear,
                                    destructive: true,
                                  );
                                  if (!confirmed || !mounted) return;
                                  await AppState().clearSavedStickers();
                                },
                              ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 0, 8, 0),
                          child: Text(
                            l10n.longPressSavedToRemove,
                            style: TextStyle(
                              fontSize: 11,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        SizedBox(
                          height: 64,
                          child: ListView(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            children: _saved.map((url) {
                              return Semantics(
                                button: true,
                                label: l10n.sendSavedSticker,
                                child: Tooltip(
                                  message: l10n.sendSavedSticker,
                                  child: Material(
                                    color: BCPalette.of(context).transparent,
                                    child: InkWell(
                                      onTap: () {
                                        _addRecent(url);
                                        widget.onSend?.call(url);
                                        _showSentSnack();
                                        Navigator.pop(context);
                                      },
                                      onLongPress: () => _removeSaved(url),
                                      child: Padding(
                                        padding: const EdgeInsets.all(4),
                                        child: Image.network(
                                          url,
                                          fit: BoxFit.contain,
                                          errorBuilder: (_, _, _) =>
                                              const Icon(Icons.broken_image),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                        const Divider(height: 8),
                      ],
                      Expanded(
                        child: _roomEmoji.isNotEmpty || _stickers.isNotEmpty
                            ? Column(
                                children: [
                                  if (_roomEmoji.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        12,
                                        8,
                                        12,
                                        0,
                                      ),
                                      child: Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Row(
                                                  children: [
                                                    Flexible(
                                                      child: Text(
                                                        '${_roomPacks.isNotEmpty ? _roomPacks.first.name : l10n.roomEmojiFallback} (${_roomEmoji.length})',
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: TextStyle(
                                                          fontSize: 12,
                                                          fontWeight:
                                                              FontWeight.w600,
                                                          color: theme
                                                              .colorScheme
                                                              .onSurfaceVariant,
                                                        ),
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                                if (_roomPacks.isNotEmpty)
                                                  Tooltip(
                                                    message: l10n
                                                        .stickersInThisPackTooltip,
                                                    child: Text(
                                                      l10n.stickerCountLabel(
                                                        _roomPacks.fold<int>(
                                                          0,
                                                          (sum, p) =>
                                                              sum +
                                                              p.stickers.length,
                                                        ),
                                                      ),
                                                      style: TextStyle(
                                                        fontSize: 11,
                                                        color: theme
                                                            .colorScheme
                                                            .onSurfaceVariant,
                                                      ),
                                                    ),
                                                  ),
                                                if (_roomPacks.isNotEmpty)
                                                  Text(
                                                    l10n.packsHave1To20Stickers,
                                                    style: TextStyle(
                                                      fontSize: 11,
                                                      color: theme
                                                          .colorScheme
                                                          .onSurfaceVariant,
                                                    ),
                                                  ),
                                                if (_roomPacks.isNotEmpty)
                                                  Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                          top: 2,
                                                        ),
                                                    child: Text(
                                                      l10n.packsHaveUpTo20Stickers,
                                                      style: TextStyle(
                                                        fontSize: 12,
                                                        color: theme
                                                            .colorScheme
                                                            .onSurfaceVariant,
                                                      ),
                                                    ),
                                                  ),
                                                const SizedBox(height: 2),
                                                Text(
                                                  l10n.stickersSendAtChatSize,
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    color: theme
                                                        .colorScheme
                                                        .onSurfaceVariant,
                                                  ),
                                                ),
                                                Text(
                                                  l10n.stickersSendAsImages,
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    color: theme
                                                        .colorScheme
                                                        .onSurfaceVariant,
                                                  ),
                                                ),
                                                Text(
                                                  l10n.changeStickerSizeInSettings,
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    color: theme
                                                        .colorScheme
                                                        .onSurfaceVariant,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          IconButton(
                                            icon: const Icon(
                                              Icons.ios_share,
                                              size: 18,
                                            ),
                                            tooltip: l10n.sharePackTooltip,
                                            onPressed: () {
                                              final name = _roomPacks.isNotEmpty
                                                  ? _roomPacks.first.name
                                                  : l10n.roomEmojiFallback;
                                              ScaffoldMessenger.of(context)
                                                ..hideCurrentSnackBar()
                                                ..showSnackBar(
                                                  SnackBar(
                                                    content: Text(
                                                      l10n.packColonName(name),
                                                    ),
                                                    duration: const Duration(
                                                      milliseconds: 1500,
                                                    ),
                                                  ),
                                                );
                                            },
                                          ),
                                        ],
                                      ),
                                    ),
                                  if (_stickers.isNotEmpty &&
                                      _roomEmoji.isEmpty)
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        12,
                                        8,
                                        12,
                                        0,
                                      ),
                                      child: Row(
                                        children: [
                                          Icon(
                                            Icons.folder_outlined,
                                            size: 14,
                                            color: theme
                                                .colorScheme
                                                .onSurfaceVariant,
                                          ),
                                          const SizedBox(width: 4),
                                          Expanded(
                                            child: Text(
                                              l10n.importedPackCount(
                                                _stickers.length,
                                              ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                                color: theme
                                                    .colorScheme
                                                    .onSurfaceVariant,
                                              ),
                                            ),
                                          ),
                                          Tooltip(
                                            message: l10n
                                                .stickersImportedFromZipTooltip,
                                            child: Text(
                                              l10n.stickerCountLabel(
                                                _stickers.length,
                                              ),
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: theme
                                                    .colorScheme
                                                    .onSurfaceVariant,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  Expanded(
                                    child: GridView.builder(
                                      padding: const EdgeInsets.all(8),
                                      gridDelegate:
                                          const SliverGridDelegateWithFixedCrossAxisCount(
                                            crossAxisCount: 4,
                                          ),
                                      itemCount:
                                          _roomEmoji.length + _stickers.length,
                                      itemBuilder: (ctx, i) {
                                        final st = i < _roomEmoji.length
                                            ? null
                                            : _stickers[i - _roomEmoji.length];
                                        final emoji = i < _roomEmoji.length
                                            ? _roomEmoji[i]
                                            : null;
                                        final url =
                                            emoji?.url ?? st?['url'] ?? '';
                                        final send =
                                            emoji?.url ?? st?['url'] ?? '';
                                        final label = emoji != null
                                            ? l10n.stickerLabelNamed(emoji.id)
                                            : ((st?['name'] ?? '').isNotEmpty
                                                  ? l10n.stickerLabelNamed(
                                                      st!['name']!,
                                                    )
                                                  : l10n.stickerLabel);
                                        return _accessibleStickerTile(
                                          label: label,
                                          onTap: widget.onSend != null
                                              ? () {
                                                  _addRecent(send);
                                                  widget.onSend!(send);
                                                  _showSentSnack();
                                                  Navigator.pop(context);
                                                }
                                              : null,
                                          onLongPress: emoji != null
                                              ? () => _showEmojiOptions(emoji)
                                              : null,
                                          child: Padding(
                                            padding: const EdgeInsets.all(4),
                                            child: url.isNotEmpty
                                                ? Image.network(
                                                    url,
                                                    fit: BoxFit.contain,
                                                    errorBuilder: (_, _, _) =>
                                                        const Icon(
                                                          Icons.broken_image,
                                                        ),
                                                  )
                                                : const Icon(
                                                    Icons.broken_image,
                                                  ),
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                ],
                              )
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

/// REQ-EMOJI-004 + REQ-EMOJI-021: "Upload a photo with a solid or busy
/// background as a new sticker; verify the app applies automatic
/// background removal before saving it to the pack" — the actual per-import
/// confirmation shown by
/// [_BCStickerManagerState._backgroundRemovalDialog]. Pulled out as a
/// standalone public widget (rather than an inline showDialog builder)
/// for the same direct-widget-testability reason as [BCManagePacksDialog]
/// below: no live Matrix backend needed, so its own Skip/Remove-backgrounds
/// choice can be driven and asserted on directly.
class BCBackgroundRemovalDialog extends StatelessWidget {
  const BCBackgroundRemovalDialog({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return AlertDialog(
      title: Text(l10n.removeBackgroundsAutomaticallyTitle),
      content: Text(l10n.removeBackgroundsExplanation),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(l10n.skip),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(l10n.removeBackgroundsAction),
        ),
      ],
    );
  }
}

/// REQ-EMOJI-004 (#3163/#3164): "Rearrange pack order in settings; changes
/// persist" — every imported pack, drag-reorderable, with a delete action.
/// Deliberately a standalone public widget (not private to
/// BCStickerManager) touching only AppState (no live Matrix backend) so
/// it's directly widget-testable, matching this app's own convention for
/// keeping personal/local-state UI hermetically testable (e.g.
/// BCEmojiPicker).
class BCManagePacksDialog extends StatefulWidget {
  const BCManagePacksDialog({super.key});

  @override
  State<BCManagePacksDialog> createState() => _BCManagePacksDialogState();
}

class _BCManagePacksDialogState extends State<BCManagePacksDialog> {
  late List<ImportedStickerPack> _packs = List.of(AppState().importedPacks);

  Future<void> _delete(String name) async {
    final l10n = L10n.of(context);
    final confirmed = await confirmDialog(
      context,
      title: l10n.deletePackTitle,
      message: l10n.deletePackMessage(name),
      confirmLabel: l10n.delete,
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await AppState().removeImportedPack(name);
    if (mounted) setState(() => _packs = List.of(AppState().importedPacks));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return AlertDialog(
      title: Text(l10n.manageStickerPacksTitle),
      content: SizedBox(
        width: 320,
        child: _packs.isEmpty
            ? Padding(
                padding: const EdgeInsets.all(8),
                child: Text(l10n.noImportedPacksYet),
              )
            : SizedBox(
                height: 300,
                child: ReorderableListView(
                  onReorderItem: (oldIndex, newIndex) {
                    setState(() {
                      final p = _packs.removeAt(oldIndex);
                      _packs.insert(newIndex, p);
                    });
                    AppState().reorderImportedPacks(
                      _packs.map((p) => p.name).toList(),
                    );
                  },
                  children: [
                    for (final p in _packs)
                      ListTile(
                        key: ValueKey(p.name),
                        leading: const Icon(Icons.drag_handle),
                        title: Text(
                          p.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          l10n.stickerCountLabel(p.stickers.length),
                        ),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete_outline),
                          tooltip: l10n.deletePackTooltip,
                          onPressed: () => _delete(p.name),
                        ),
                      ),
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.done),
        ),
      ],
    );
  }
}

/// purpose: REQ-EMOJI-021 — while the ONNX Runtime library is downloaded for
/// the first ML background removal, shows a progress bar with the size
/// received and a Cancel button; renders nothing otherwise.
/// intent: listens to [OnnxRuntimeProvisioner.progress]; Cancel aborts the
/// download, the import then continues with the plain-background pass only.
class _OnnxRuntimeDownloadBar extends StatelessWidget {
  const _OnnxRuntimeDownloadBar();

  static String _mb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    final ort = OnnxRuntimeProvisioner.instance;
    return ValueListenableBuilder<OnnxFetchProgress?>(
      valueListenable: ort.progress,
      builder: (context, p, _) {
        if (p == null) return const SizedBox.shrink();
        final l10n = L10n.of(context);
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.onnxRuntimeDownloadProgress(_mb(p.received), _mb(p.total)),
                style: const TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: LinearProgressIndicator(
                      value: p.total > 0 ? p.received / p.total : null,
                    ),
                  ),
                  TextButton(onPressed: ort.cancel, child: Text(l10n.cancel)),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}
