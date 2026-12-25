// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_MEDIA_SETTINGS
/// purpose: Settings page for media display: auto-display images, sticker size,
/// GIF autoplay, message preview line count and bubble radius.
// END_MEDIA_SETTINGS

/// Media settings: auto-display images (#1747), sticker size (#2491), GIF autoplay
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/store_choice.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show MediaSettingsIds, MediaSettingsKeys;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/widgets/bc_hover_tip.dart';
import 'package:barechat/barechat/ui/widgets/settings_shell.dart';
import 'package:flutter/material.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

class BCMediaSettings extends StatefulWidget {
  const BCMediaSettings({super.key});
  @override
  State<BCMediaSettings> createState() => _BCMediaSettingsState();
}

class _BCMediaSettingsState extends State<BCMediaSettings> {
  final AppState _app = AppState();

  // REQ-PLAT-026: real, computed on-disk usage for the decrypted-media
  // cache, not a blank/"calculating" placeholder — and a working manual
  // purge (barechat_clear_media_cache), replacing what used to be an
  // honest-but-inert "there is no manual purge" message.
  int? _cacheBytes;
  int? _archiveBytes;
  bool _clearingCache = false;

  @override
  void initState() {
    super.initState();
    _app.addListener(_onChanged);
    _refreshCacheSize();
    _refreshArchiveSize();
  }

  @override
  void dispose() {
    _app.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _refreshCacheSize() async {
    final bytes = await _app.backend.mediaCacheSize();
    if (mounted) setState(() => _cacheBytes = bytes);
  }

  Future<void> _refreshArchiveSize() async {
    int bytes;
    try {
      bytes = await _app.backend.mediaArchiveSize();
    } catch (_) {
      bytes = 0;
    }
    if (mounted) setState(() => _archiveBytes = bytes);
  }

  /// The only action that removes the permanent media archive; "Clear cache"
  /// above never does (docs/adr-local-history.md D6).
  Future<void> _deleteArchive() async {
    final l10n = L10n.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.deleteMediaArchive),
        content: Text(l10n.deleteMediaArchiveBody),
        actions: [
          withSemanticsId(MediaSettingsIds.deleteDialogCancel, TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l10n.cancel),
          )),
          withSemanticsId(MediaSettingsIds.deleteDialogConfirm, FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l10n.deleteMediaArchive),
          )),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _app.backend.deleteMediaArchive();
    if (mounted) setState(() => _archiveBytes = 0);
  }

  Future<void> _clearCache() async {
    setState(() => _clearingCache = true);
    final freed = await _app.backend.clearMediaCache();
    if (!mounted) return;
    setState(() {
      _clearingCache = false;
      _cacheBytes = 0;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(L10n.of(context).clearedMediaCache(_formatBytes(freed))),
      ),
    );
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024)
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Semantics(
          header: true,
          child: Tooltip(
            message: l10n.mediaPreferencesTooltip,
            child: Text(l10n.mediaAndDisplay),
          ),
        ),
      ),
      body: BCSettingsList(
        children: [
          BCSettingsCard(children: [
            Padding(
              padding: const EdgeInsets.only(top: BCTokens.space8),
              child: Tooltip(
                message: l10n.playMediaAutomaticallyTooltip,
                child: Text(
                  l10n.autoplayStatus(
                    _app.boolOf(SettingKeys.autoImages) ? l10n.stateOn : l10n.stateOff,
                  ),
                  style: TextStyle(
                    fontSize: BCTokens.sizeBodySmall,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            BCSettingsSliderRow(
              title: Text(l10n.messageFontSize),
              value: Text('${_app.doubleOf(SettingKeys.fontSize)}'),
              slider: withSemanticsId(MediaSettingsIds.fontSizeSlider, BCSlider(
                  value: _app.doubleOf(SettingKeys.fontSize),
                  min: 11,
                  max: 22,
                  onChanged: (v) => storeChoice(context, () => _app.setDouble(SettingKeys.fontSize, v)),
                  divisions: 11,
              )),
              leading: const BCSettingsPlate(BCIcon(BCIcons.textSize)),
            ),
            BCHoverTip(
              semanticsTooltip: true,
              message: l10n.loadImagesAutomaticallyTooltip,
              child: withSemanticsId(MediaSettingsIds.autoLoadImages, SwitchListTile(
                title: Text(l10n.autoLoadImages),
                value: _app.boolOf(SettingKeys.autoImages),
                onChanged: (v) => storeChoice(context, () => _app.setBool(SettingKeys.autoImages, v)),
                secondary: const BCSettingsPlate(BCIcon(BCIcons.image)),
              )),
            ),
            Padding(
              padding: const EdgeInsets.only(top: BCTokens.space4),
              child: Text(
                l10n.autoplayPlaysMediaWithoutTapping,
                style: TextStyle(
                  fontSize: BCTokens.sizeBodySmall,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: BCTokens.space4),
              child: Text(
                _app.boolOf(SettingKeys.autoImages)
                    ? l10n.imagesLoadInFullWhenMessagesArrive
                    : l10n.imagesLoadAsThumbnails,
                style: TextStyle(
                  fontSize: BCTokens.sizeBodySmall,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: BCTokens.space4),
              child: Text(
                l10n.imagesLoadAsThumbnailsForSpeed,
                style: TextStyle(
                  fontSize: BCTokens.sizeBodySmall,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: BCTokens.space4),
              child: Text(
                l10n.previewImagesLoadFaster,
                style: TextStyle(
                  fontSize: BCTokens.sizeBodySmall,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: BCTokens.space4),
              child: Text(
                l10n.mediaLoadsAsYouScroll,
                style: TextStyle(
                  fontSize: BCTokens.sizeBodySmall,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            withSemanticsId(MediaSettingsIds.linkPreviews, SwitchListTile(
              title: Text(l10n.showLinkPreviews),
              subtitle: Text(l10n.showLinkPreviewsDescription),
              value: _app.boolOf(SettingKeys.linkPreviews),
              onChanged: (v) => storeChoice(context, () => _app.setBool(SettingKeys.linkPreviews, v)),
              secondary: const BCSettingsPlate(BCIcon(BCIcons.link)),
            )),
            withSemanticsId(MediaSettingsIds.showCaptions, SwitchListTile(
              title: Text(l10n.showImageCaptions),
              subtitle: Text(l10n.showImageCaptionsDescription),
              value: _app.boolOf(SettingKeys.showCaptions),
              onChanged: (v) => storeChoice(context, () => _app.setBool(SettingKeys.showCaptions, v)),
              secondary: const BCSettingsPlate(BCIcon(BCIcons.captions)),
            )),
            BCSettingsSliderRow(
              title: Text(l10n.stickerSize),
              value: Text('${_app.doubleOf(SettingKeys.stickerSize).toInt()}%'),
              slider: withSemanticsId(MediaSettingsIds.stickerSizeSlider, BCSlider(
                  value: _app.doubleOf(SettingKeys.stickerSize),
                  min: 50,
                  max: 150,
                  onChanged: (v) => storeChoice(context, () => _app.setDouble(SettingKeys.stickerSize, v)),
                  divisions: 10,
              )),
              leading: const BCSettingsPlate(BCIcon(BCIcons.spark)),
            ),
            BCSettingsSliderRow(
              title: Text(l10n.messagePreviewLines),
              value: Text('${_app.doubleOf(SettingKeys.previewLines).toInt()}'),
              slider: withSemanticsId(MediaSettingsIds.previewLinesSlider, BCSlider(
                  value: _app.doubleOf(SettingKeys.previewLines) == 0
                      ? 8
                      : _app.doubleOf(SettingKeys.previewLines),
                  min: 1,
                  max: 15,
                  onChanged: (v) => storeChoice(context, () => _app.setDouble(SettingKeys.previewLines, v)),
                  divisions: 14,
              )),
              leading: const BCSettingsPlate(BCIcon(BCIcons.textLines)),
            ),
            BCSettingsSliderRow(
              title: Text(l10n.bubbleRadius),
              value: Text(
                '${_app.doubleOf(SettingKeys.bubbleRadius)}',
              ),
              slider: withSemanticsId(MediaSettingsIds.bubbleRadiusSlider, BCSlider(
                  value: _app.doubleOf(SettingKeys.bubbleRadius),
                  min: 4,
                  max: 20,
                  onChanged: (v) => storeChoice(context, () => _app.setDouble(SettingKeys.bubbleRadius, v)),
                  divisions: 8,
              )),
              leading: const BCSettingsPlate(BCIcon(BCIcons.corner)),
            ),
            Padding(
              padding: const EdgeInsets.only(top: BCTokens.space8),
              child: Text(
                l10n.mediaPreferencesApplyToNewMessages,
                style: TextStyle(
                  fontSize: BCTokens.sizeBodySmall,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: BCTokens.space4),
              child: Text(
                l10n.downloadingUsesYourDataConnection,
                style: TextStyle(
                  fontSize: BCTokens.sizeBodySmall,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ]),
          BCSettingsCard(title: l10n.storage, children: [
            ListTile(
              leading: const BCSettingsPlate(BCIcon(BCIcons.database)),
              title: Text(l10n.mediaCache),
              subtitle: Text(
                _cacheBytes == null
                    ? l10n.calculatingEllipsis
                    : l10n.decryptedAttachmentsOnThisDevice(
                        _formatBytes(_cacheBytes!),
                      ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: BCTokens.space4),
              child: Text(
                // Automatic eviction (barechat_decrypt_media's cap, REQ-PLAT-026):
                // this is why the number above rarely climbs much past ~400 MB
                // even after opening a lot of media without ever pressing "Clear".
                l10n.mediaCacheKeptUnder400MB,
                style: TextStyle(
                  fontSize: BCTokens.sizeBodySmall,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: BCTokens.space8, bottom: BCTokens.space8),
              child: withSemanticsId(MediaSettingsIds.clearMediaCache, OutlinedButton.icon(
                onPressed: _clearingCache || (_cacheBytes ?? 0) == 0
                    ? null
                    : _clearCache,
                icon: _clearingCache
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const BCIcon(BCIcons.trash),
                label: Text(l10n.clearMediaCacheNow),
              )),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: BCTokens.space8),
              child: Text(
                l10n.attachmentsReDownloadedExplanation,
                style: TextStyle(
                  fontSize: BCTokens.sizeBodySmall,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            withSemanticsId(MediaSettingsIds.mediaArchiveTile, ListTile(
              key: MediaSettingsKeys.mediaArchiveTile,
              leading: const BCSettingsPlate(BCIcon(BCIcons.box)),
              title: Text(l10n.mediaArchive),
              subtitle: Text(
                _archiveBytes == null
                    ? l10n.calculatingEllipsis
                    : l10n.mediaArchiveSize(_formatBytes(_archiveBytes!)),
              ),
            )),
            Padding(
              padding: const EdgeInsets.only(bottom: BCTokens.space8),
              child: withSemanticsId(MediaSettingsIds.mediaArchiveDelete, OutlinedButton.icon(
                key: MediaSettingsKeys.mediaArchiveDelete,
                onPressed: (_archiveBytes ?? 0) == 0 ? null : _deleteArchive,
                icon: const BCIcon(BCIcons.trash),
                label: Text(l10n.deleteMediaArchive),
              )),
            ),
          ]),
        ],
      ),
    );
  }
}
