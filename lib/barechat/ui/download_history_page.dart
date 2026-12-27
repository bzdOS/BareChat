// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
/// purpose: Lists every file BareChat has saved to device storage
/// (REQ-MEDIA-037, issues #3214/#3331), with an "Open file" action per
/// entry that launches the platform's own default app for that file type.
import 'dart:io';

import 'package:barechat/barechat/features/open_external.dart';
import 'package:barechat/barechat/features/safe_file_name.dart';
import 'package:barechat/barechat/features/download_history.dart';
import 'package:barechat/barechat/features/locale_fallbacks.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/widgets/settings_shell.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

class BCDownloadHistory extends StatefulWidget {
  const BCDownloadHistory({super.key});

  @override
  State<BCDownloadHistory> createState() => _BCDownloadHistoryState();
}

class _BCDownloadHistoryState extends State<BCDownloadHistory> {
  List<DownloadEntry> _entries = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final entries = await DownloadHistory.list();
    if (mounted)
      setState(() {
        _entries = entries;
        _loading = false;
      });
  }

  Future<void> _open(DownloadEntry entry) async {
    if (!File(entry.path).existsSync()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(L10n.of(context).fileNoLongerExistsAtSavedLocation),
          ),
        );
      }
      return;
    }
    // a kind the system could run is shown in its folder, not opened
    if (!isOpenableName(entry.path.split(RegExp(r'[/\\]')).last)) {
      if (!await showFolderOf(entry.path) && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(L10n.of(context).chatViewFileTypeNotOpened)),
        );
      }
      return;
    }
    final opened = await DownloadHistory.open(entry.path);
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).noAppAvailableToOpenFile)),
      );
    }
  }

  Future<void> _remove(DownloadEntry entry) async {
    await DownloadHistory.removeAt(entry.path, entry.savedAtMs);
    if (mounted)
      setState(
        () => _entries.removeWhere(
          (e) => e.path == entry.path && e.savedAtMs == entry.savedAtMs,
        ),
      );
  }

  Future<void> _clearAll() async {
    await DownloadHistory.clear();
    if (mounted) setState(() => _entries = []);
  }

  BCGlyph _iconFor(DownloadEntry entry) {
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
    if (name.endsWith('.pdf')) return BCIcons.filePdf;
    return BCIcons.file;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Semantics(header: true, child: Text(l10n.downloads)),
        actions: [
          if (_entries.isNotEmpty)
            IconButton(
              tooltip: l10n.clearDownloadHistory,
              icon: const BCIcon(BCIcons.trashSweep),
              onPressed: _clearAll,
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _entries.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  l10n.downloadHistoryEmptyExplanation,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            )
          : BCSettingsList.builder(
              itemCount: _entries.length,
              itemBuilder: (context, i) {
                final entry = _entries[i];
                return BCSettingsCard(children: [ListTile(
                  leading: BCSettingsPlate(BCIcon(_iconFor(entry))),
                  title: Text(
                    entry.filename,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    '${DateFormat.yMMMd(dateLocaleName(Localizations.localeOf(context))).add_jm().format(entry.savedAt)}\n${entry.path}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  isThreeLine: true,
                  onTap: () => _open(entry),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: l10n.openFile,
                        icon: const BCIcon(BCIcons.external),
                        onPressed: () => _open(entry),
                      ),
                      IconButton(
                        tooltip: l10n.removeFromHistory,
                        icon: const BCIcon(BCIcons.x),
                        onPressed: () => _remove(entry),
                      ),
                    ],
                  ),
                )]);
              },
            ),
    );
  }
}
