// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
/// purpose: REQ-FIND-004 (issue #11: "The share screen needs a search
/// box") — a search box over files BareChat itself already knows about,
/// shown before falling through to the native OS file picker. The native
/// picker's own filtering (if it has any) is entirely outside this app's
/// control and not guaranteed on every platform (e.g. plain GTK/Windows
/// dialogs); this sheet is what BareChat *can* actually offer: type a
/// filename and the (already-attached-before) list filters live, instead
/// of scrolling through it.
import 'package:barechat/barechat/features/locale_fallbacks.dart';
import 'package:barechat/barechat/features/sent_file_history.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show ChatIds, ChatKeys;
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// Returned by [BCRecentFilesPicker] when the user taps "Browse files…"
/// instead of picking a remembered recent file — distinct from `null`,
/// which means the sheet was dismissed with nothing chosen.
const Object kBrowseFilesRequested = Object();

class BCRecentFilesPicker extends StatefulWidget {
  const BCRecentFilesPicker({super.key});

  @override
  State<BCRecentFilesPicker> createState() => _BCRecentFilesPickerState();
}

class _BCRecentFilesPickerState extends State<BCRecentFilesPicker> {
  List<SentFileEntry> _all = [];
  bool _loading = true;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final entries = await SentFileHistory.list();
    if (mounted)
      setState(() {
        _all = entries;
        _loading = false;
      });
  }

  List<SentFileEntry> get _filtered {
    if (_query.isEmpty) return _all;
    final q = _query.toLowerCase();
    return _all.where((e) => e.filename.toLowerCase().contains(q)).toList();
  }

  Future<void> _remove(SentFileEntry entry) async {
    await SentFileHistory.removeAt(entry.path);
    if (mounted) setState(() => _all.removeWhere((e) => e.path == entry.path));
  }

  BCGlyph _iconFor(SentFileEntry entry) {
    final mime = entry.mimeType;
    final name = entry.filename.toLowerCase();
    if (mime.startsWith('image/') ||
        name.endsWith('.jpg') ||
        name.endsWith('.jpeg') ||
        name.endsWith('.png') ||
        name.endsWith('.gif') ||
        name.endsWith('.webp')) {
      return BCIcons.image;
    }
    if (mime.startsWith('video/') ||
        name.endsWith('.mp4') ||
        name.endsWith('.webm') ||
        name.endsWith('.mov')) {
      return BCIcons.video;
    }
    if (mime.startsWith('audio/') ||
        name.endsWith('.mp3') ||
        name.endsWith('.wav')) {
      return BCIcons.music;
    }
    if (name.endsWith('.pdf')) return BCIcons.filePdf;
    return BCIcons.file;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final filtered = _filtered;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      (maybeL10n(context)?.recentFilesTitle ?? 'Send a file'),
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  Semantics(
                    identifier: ChatIds.recentFilesBrowse,
                    child: TextButton.icon(
                      key: ChatKeys.recentFilesBrowse,
                      icon: const Icon(Icons.folder_open_outlined),
                      label: Text((maybeL10n(context)?.recentFilesBrowse ?? 'Browse files…')),
                      onPressed: () =>
                          Navigator.pop(context, kBrowseFilesRequested),
                    ),
                  ),
                ],
              ),
            ),
            if (_all.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  autofocus: false,
                  onChanged: (v) => setState(() => _query = v),
                  decoration: InputDecoration(
                    hintText: (maybeL10n(context)?.recentFilesSearchHint ?? 'Search recent files...'),
                    isDense: true,
                    prefixIcon: const BCIcon(BCIcons.search, size: 20),
                  ),
                ),
              ),
            const SizedBox(height: 4),
            Flexible(
              child: _loading
                  ? const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  : _all.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                      child: Text(
                        (maybeL10n(context)?.recentFilesEmpty ?? 'Files you send from your device appear here so you can quickly find and resend them.'),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  : filtered.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        (maybeL10n(context)?.recentFilesNoMatches ?? 'No matching files'),
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  : ListView.builder(
                    addAutomaticKeepAlives: false,
                      shrinkWrap: true,
                      itemCount: filtered.length,
                      itemBuilder: (context, i) {
                        final entry = filtered[i];
                        // START_RECENT_FILE_ITEM_SEMA
                        /// purpose: A remembered-file row carries its schema
                        ///   semantics id so the harness asserts it by id, not
                        ///   by caption.
                        // END_RECENT_FILE_ITEM_SEMA
                        return Semantics(
                          identifier: ChatIds.recentFilesItem,
                          child: ListTile(
                            key: ChatKeys.recentFilesItem(i),
                            leading: BCIcon(_iconFor(entry)),
                            title: Text(
                              entry.filename,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              DateFormat.yMMMd(dateLocaleName(Localizations.localeOf(context))).add_jm().format(entry.sentAt),
                            ),
                            onTap: () => Navigator.pop(context, entry),
                            trailing: IconButton(
                              tooltip: (maybeL10n(context)?.recentFilesRemove ?? 'Remove from recent files'),
                              icon: const BCIcon(BCIcons.x, size: 18),
                              onPressed: () => _remove(entry),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
