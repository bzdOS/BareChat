// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_THEME_SETTINGS
/// purpose: Theme selection — OLED dark, light, system, custom accent.
// END_THEME_SETTINGS
import 'package:barechat/barechat/app/app_dirs.dart';
import 'package:barechat/barechat/ui/store_choice.dart';
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/ui/widgets/bc_hover_tip.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/app/theme_file_codec.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/utils/color_value.dart';
import 'package:barechat/widgets/theme_builder.dart';
import 'package:barechat/barechat/features/linux_file_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

class BCThemeSettings extends StatefulWidget {
  final ValueChanged<ThemeMode>? onChanged;
  const BCThemeSettings({super.key, this.onChanged});
  @override
  State<BCThemeSettings> createState() => _BCThemeSettingsState();
}

class _BCThemeSettingsState extends State<BCThemeSettings> {
  static double get _defaultFontSize => kSettings
      .firstWhere((s) => s.key == SettingKeys.fontSize)
      .unchosen
      .toDouble();

  static final Color _defaultAccent = BCTokens.light.acc;
  static final List<(Color, String)> _accentPresets = [
    (BCTokens.light.accentPurple, 'purple'),
    (BCTokens.light.accentBlue, 'blue'),
    (BCTokens.light.accentTeal, 'teal'),
    (BCTokens.light.accentGreen, 'green'),
    (BCTokens.light.accentOrange, 'orange'),
    (BCTokens.light.accentRed, 'red'),
    (BCTokens.light.accentPink, 'pink'),
    (BCTokens.light.accentIndigo, 'indigo'),
    (BCTokens.light.accentCyan, 'cyan'),
    (BCTokens.light.accentAmber, 'amber'),
  ];

  /// Maps [_accentPresets]' stable English keys to their localized display
  /// names — the presets list itself stays a `final` (needed for the
  /// `for (final (color, name) in _accentPresets)` loop below), so the
  /// user-facing name can't live inside it directly.
  static String _accentPresetName(L10n l10n, String key) {
    switch (key) {
      case 'purple':
        return l10n.colorPurple;
      case 'blue':
        return l10n.colorBlue;
      case 'teal':
        return l10n.colorTeal;
      case 'green':
        return l10n.colorGreen;
      case 'orange':
        return l10n.colorOrange;
      case 'red':
        return l10n.colorRed;
      case 'pink':
        return l10n.colorPink;
      case 'indigo':
        return l10n.colorIndigo;
      case 'cyan':
        return l10n.colorCyan;
      case 'amber':
        return l10n.colorAmber;
      default:
        return key;
    }
  }

  static final List<int> _chatBackgroundPresets = [
    BCTokens.dark.bg.toARGB32(),
    BCTokens.dark.bg1.toARGB32(),
    BCTokens.dark.sur.toARGB32(),
    BCTokens.dark.sur2.toARGB32(),
    BCTokens.dark.slateSoft.toARGB32(),
    BCTokens.dark.bd.toARGB32(),
    BCTokens.dark.bd2.toARGB32(),
  ];

  ThemeMode _mode = ThemeMode.system;
  bool _oled = false;
  bool _compact = false;
  bool _reduceAnimations = false;
  double _fontSize = _defaultFontSize;
  Color? _accent;
  int _chatBackground = 0;
  String? _wallpaperPath;
  bool _wallpaperBusy = false;
  bool _exportThemeBusy = false;
  bool _importThemeBusy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _mode = ThemeController.of(context).themeMode;
      _oled = AppState().boolOf(SettingKeys.oledMode);
      _compact = AppState().boolOf(SettingKeys.compactMode);
      _reduceAnimations = AppState().boolOf(SettingKeys.reduceAnimations);
      _fontSize = _readFontSize();
      _accent = ThemeController.of(context).primaryColor;
      _chatBackground = _readChatBackground();
      _wallpaperPath = AppState().wallpaperPath;
    });
  }

  int _readChatBackground() {
    return AppState().doubleOf(SettingKeys.chatBackground).toInt();
  }

  double _readFontSize() {
    final stored = AppState().doubleOf(SettingKeys.fontSize);
    return stored == 0 ? _defaultFontSize : stored;
  }

  Future<void> _setMode(ThemeMode m) async {
    final was = _mode;
    setState(() => _mode = m);
    final stored = await storeChoice(
      context,
      () => ThemeController.of(context).setThemeMode(m),
      revert: () {
        if (mounted) setState(() => _mode = was);
      },
    );
    if (stored) widget.onChanged?.call(m);
  }

  Future<void> _setOled(bool v) {
    final was = _oled;
    setState(() => _oled = v);
    return storeChoice(
      context,
      () => AppState().setBool(SettingKeys.oledMode, v),
      revert: () {
        if (mounted) setState(() => _oled = was);
      },
    );
  }

  Future<void> _setCompact(bool v) {
    final was = _compact;
    setState(() => _compact = v);
    return storeChoice(
      context,
      () => AppState().setBool(SettingKeys.compactMode, v),
      revert: () {
        if (mounted) setState(() => _compact = was);
      },
    );
  }

  Future<void> _setReduceAnimations(bool v) {
    final was = _reduceAnimations;
    setState(() => _reduceAnimations = v);
    return storeChoice(
      context,
      () => AppState().setBool(SettingKeys.reduceAnimations, v),
      revert: () {
        if (mounted) setState(() => _reduceAnimations = was);
      },
    );
  }

  Future<void> _setFontSize(double v) {
    final was = _fontSize;
    setState(() => _fontSize = v);
    return storeChoice(
      context,
      () => AppState().setDouble(SettingKeys.fontSize, v),
      revert: () {
        if (mounted) setState(() => _fontSize = was);
      },
    );
  }

  Future<void> _setAccent(Color? color) {
    final was = _accent;
    setState(() => _accent = color);
    return storeChoice(
      context,
      () => ThemeController.of(context).setPrimaryColor(color),
      revert: () {
        if (mounted) setState(() => _accent = was);
      },
    );
  }

  Future<void> _setChatBackground(int value) {
    final was = _chatBackground;
    setState(() => _chatBackground = value);
    return storeChoice(
      context,
      () => AppState().setDouble(SettingKeys.chatBackground, value.toDouble()),
      revert: () {
        if (mounted) setState(() => _chatBackground = was);
      },
    );
  }

  /// REQ-THEME-025: snapshot the current theme settings to a JSON file,
  /// same "write straight to Downloads, fall back to app documents"
  /// pattern chat_view.dart's `_exportChat` already uses for exporting a
  /// room, rather than a file_picker "Save As" dialog (which this codebase
  /// doesn't use anywhere for saving, only for picking existing files).
  Future<void> _exportTheme() async {
    setState(() => _exportThemeBusy = true);
    final data = BCThemeFileData(
      mode: _mode.name,
      oled: _oled,
      compact: _compact,
      reduceAnimations: _reduceAnimations,
      fontSize: _fontSize,
      accent: _accent?.hexValue,
      chatBackground: _chatBackground,
    );
    try {
      final dir = await AppDirs.downloads() ?? await AppDirs.documents();
      final file = File(
        '${dir.path}/barechat_theme_${DateTime.now().millisecondsSinceEpoch}.json',
      );
      await file.writeAsString(data.encode());
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(L10n.of(context).themeExportedTo(file.path))),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(L10n.of(context).exportFailedMessage(e.toString())),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _exportThemeBusy = false);
    }
  }

  /// REQ-THEME-025: pick a `.json` theme file (same `FilePicker.platform
  /// .pickFiles` pattern sticker_manager.dart's pack import and
  /// chat_view.dart's GIF/attachment pickers already use) and apply it via
  /// the exact same setters the UI's own controls call, so an imported
  /// theme persists identically to one set by hand — no separate
  /// "import" persistence path to get wrong.
  Future<void> _importTheme() async {
    setState(() => _importThemeBusy = true);
    try {
      final result = Platform.isLinux
          ? await LinuxFilePickerWithParent.pickFiles(
              type: FileType.custom,
              allowedExtensions: ['json'],
              withData: true,
            )
          : await FilePicker.platform.pickFiles(
              // Windows: without an owner the dialog can drop behind the app, and
              // its blocked isolate then keeps the process alive after exit.
              lockParentWindow: true,
              type: FileType.custom,
              allowedExtensions: ['json'],
              withData: true,
            );
      if (result == null || result.files.isEmpty) return;
      final bytes = result.files.first.bytes;
      if (bytes == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(L10n.of(context).couldNotReadSelectedFile)),
          );
        }
        return;
      }
      BCThemeFileData data;
      try {
        data = BCThemeFileData.decode(utf8.decode(bytes));
      } on ThemeFileFormatException catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(L10n.of(context).notAValidThemeFile(e.message)),
            ),
          );
        }
        return;
      }
      await _applyThemeFile(data);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(L10n.of(context).themeImported)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(L10n.of(context).importFailedMessage(e.toString())),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _importThemeBusy = false);
    }
  }

  Future<void> _applyThemeFile(BCThemeFileData data) async {
    await _setMode(ThemeMode.values.byName(data.mode));
    await _setOled(data.oled);
    await _setCompact(data.compact);
    await _setReduceAnimations(data.reduceAnimations);
    await _setFontSize(data.fontSize);
    await _setAccent(data.accent == null ? null : Color(data.accent!));
    await _setChatBackground(data.chatBackground);
  }

  /// REQ-MEDIA-012 (FC #783/#282): pick an image and set it as the chat
  /// wallpaper, copying it into the app's own documents directory under a
  /// fixed filename ("chat_wallpaper" plus the source extension) so it (a) survives restarts —
  /// AppState only persists the path, the bytes live on disk independent of
  /// the picker's own (often temporary/cache) source location — and (b)
  /// re-picking overwrites rather than accumulating old wallpaper files.
  Future<void> _pickWallpaper() async {
    final picked = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (picked == null || !mounted) return;
    // REQ-CHAT-049/#2533: `ImagePicker`'s gallery source keeps most
    // platforms' native picker UI restricted to images already, but that's
    // an OS-level restriction, not an app-level check — a desktop file
    // dialog can be less strict, and either way a bad pick should show a
    // specific, own error rather than either silently "working" with a
    // non-image file or failing later with a generic upload/decode error.
    final mimeType = mimeTypeFromExtension(picked.name);
    if (mimeType == null || !mimeType.startsWith('image/')) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).pleaseChooseImageForWallpaper)),
      );
      return;
    }
    setState(() => _wallpaperBusy = true);
    try {
      final bytes = await picked.readAsBytes();
      final dir = await AppDirs.documents();
      final ext = _extensionOf(picked.name) ?? '.jpg';
      // Delete any previous wallpaper first — it may have had a different
      // extension than this new pick, which a plain overwrite wouldn't
      // clean up.
      final old = AppState().wallpaperPath;
      if (old != null) {
        final oldFile = File(old);
        if (await oldFile.exists()) await oldFile.delete();
      }
      final file = File('${dir.path}/chat_wallpaper$ext');
      await file.writeAsBytes(bytes, flush: true);
      await AppState().setWallpaperPath(file.path);
      if (!mounted) return;
      setState(() => _wallpaperPath = file.path);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(L10n.of(context).failedToSetWallpaper(e.toString())),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _wallpaperBusy = false);
    }
  }

  Future<void> _removeWallpaper() async {
    final path = _wallpaperPath;
    await AppState().setWallpaperPath(null);
    if (path != null) {
      try {
        final file = File(path);
        if (await file.exists()) await file.delete();
      } catch (_) {
        // Best-effort disk cleanup: the wallpaper is already cleared from
        // AppState above (so the user's chosen "no wallpaper" state is
        // correct either way) — a failure here just leaves an orphaned
        // image file behind, which has no user-visible effect.
      }
    }
    if (mounted) setState(() => _wallpaperPath = null);
  }

  static String? _extensionOf(String name) {
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) return null;
    return name.substring(dot).toLowerCase();
  }

  Future<void> _resetToDefault() async {
    final l10n = L10n.of(context);
    final confirmed = await confirmDialog(
      context,
      title: l10n.resetThemeTitle,
      message: l10n.resetThemeConfirmMessage,
      confirmLabel: l10n.reset,
    );
    if (!confirmed || !mounted) return;
    final controller = ThemeController.of(context);
    await controller.setThemeMode(ThemeMode.system);
    await controller.setPrimaryColor(null);
    await AppState().setBool(SettingKeys.oledMode, false);
    await AppState().setBool(SettingKeys.compactMode, false);
    await AppState().setBool(SettingKeys.reduceAnimations, false);
    await AppState().setDouble(SettingKeys.fontSize, 0);
    await AppState().setDouble(SettingKeys.chatBackground, 0);
    await _removeWallpaper();
    if (!mounted) return;
    setState(() {
      _mode = ThemeMode.system;
      _oled = false;
      _compact = false;
      _reduceAnimations = false;
      _fontSize = _defaultFontSize;
      _accent = null;
      _chatBackground = 0;
    });
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(l10n.themeResetToDefault)));
  }

  Widget _accentSwatch(Color color, String name) {
    final selected = _accent == color;
    final l10n = L10n.of(context);
    return Semantics(
      button: true,
      label: l10n.accentColorSemanticsLabel(name),
      child: Tooltip(
        message: l10n.accentColorTooltip(name),
        child: Material(
          type: MaterialType.circle,
          color: color,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () => _setAccent(color),
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected
                      ? Theme.of(context).colorScheme.onSurface
                      : Colors.transparent,
                  width: 3,
                ),
              ),
              child: selected
                  // Fixed on purpose: white check on the arbitrary swatch.
                  ? Icon(Icons.check, size: 20, color: BCTokens.light.accInk)
                  : null,
            ),
          ),
        ),
      ),
    );
  }

  Widget _defaultSwatch() {
    final selected = _accent == null;
    final scheme = Theme.of(context).colorScheme;
    final l10n = L10n.of(context);
    return Semantics(
      button: true,
      label: l10n.resetAccentColorToDefaultSemantics,
      child: Tooltip(
        message: l10n.resetToDefaultAccentColorTooltip,
        child: Material(
          type: MaterialType.circle,
          color: Colors.transparent,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () => _setAccent(null),
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? scheme.onSurface : scheme.outline,
                  width: 3,
                ),
              ),
              child: const Icon(Icons.block, size: 22),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAccentSection() {
    final current = _accent ?? _defaultAccent;
    final l10n = L10n.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(),
        ListTile(
          leading: CircleAvatar(backgroundColor: current),
          title: Text(l10n.accentColorTitle),
          subtitle: const Text('FC #2228'),
          trailing: TextButton(
            onPressed: () => _setAccent(null),
            child: Text(l10n.reset),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: Tooltip(
            message: l10n.highlightColorTooltip,
            child: Text(
              l10n.accentLabel,
              style: TextStyle(
                fontSize: BCTokens.sizeBodySmall,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final (color, key) in _accentPresets)
                _accentSwatch(color, _accentPresetName(l10n, key)),
              _defaultSwatch(),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: current,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                l10n.previewLabel,
                style: TextStyle(color: current, fontSize: BCTokens.sizeBodySmall),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(
            l10n.pickAccentColorExplanation,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: BCHoverTip(
            semanticsTooltip: true,
            message: l10n.bubbleStyleTooltip,
            child: Text(
              l10n.bubbleStyleLabel,
              style: TextStyle(
                fontSize: BCTokens.sizeBody,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(
            l10n.bubbleRadiusFollowsAccent,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(
            l10n.accentTintsBubblesAndHighlights,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(
            l10n.accentTintsWholeUI,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(
            l10n.accentAppliesToAllScreens,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }

  Widget _chatBackgroundSwatch(int value) {
    final selected = _chatBackground == value;
    final hex = value.toRadixString(16).padLeft(6, '0').toUpperCase();
    final l10n = L10n.of(context);
    return Semantics(
      button: true,
      label: l10n.chatBackgroundColorSemanticsLabel(hex),
      child: Tooltip(
        message: l10n.chatBackgroundColorTooltip(hex),
        child: Material(
          type: MaterialType.circle,
          color: Color(value),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () => _setChatBackground(value),
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected
                      ? Theme.of(context).colorScheme.onSurface
                      : Colors.transparent,
                  width: 3,
                ),
              ),
              child: selected
                  // Fixed on purpose: white check on the arbitrary swatch.
                  ? Icon(Icons.check, size: 20, color: BCTokens.light.accInk)
                  : null,
            ),
          ),
        ),
      ),
    );
  }

  Widget _chatBackgroundDefaultSwatch() {
    final selected = _chatBackground == 0;
    final scheme = Theme.of(context).colorScheme;
    final resetChatBackgroundText = L10n.of(
      context,
    ).resetChatBackgroundToDefault;
    return Semantics(
      button: true,
      label: resetChatBackgroundText,
      child: Tooltip(
        message: resetChatBackgroundText,
        child: Material(
          type: MaterialType.circle,
          color: Colors.transparent,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () => _setChatBackground(0),
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? scheme.onSurface : scheme.outline,
                  width: 3,
                ),
              ),
              child: const Icon(Icons.block, size: 22),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildChatBackgroundSection() {
    final current = _chatBackground == 0
        ? Theme.of(context).colorScheme.surface
        : Color(_chatBackground);
    final l10n = L10n.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(),
        ListTile(
          leading: CircleAvatar(backgroundColor: current),
          title: Text(l10n.chatBackgroundTitle),
          subtitle: Text(l10n.backgroundTintSubtitle),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final value in _chatBackgroundPresets)
                _chatBackgroundSwatch(value),
              _chatBackgroundDefaultSwatch(),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(
            l10n.chatBackgroundTintExplanation,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        _buildWallpaperSection(),
      ],
    );
  }

  /// REQ-MEDIA-012 (FC #783/#282): a custom background *image*, separate
  /// from the plain color tint above — [_wallpaperPath] wins over
  /// [_chatBackground] when both are set (see BCChatView's body Container).
  Widget _buildWallpaperSection() {
    final path = _wallpaperPath;
    final l10n = L10n.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(),
        ListTile(
          leading: path != null
              ? ClipRRect(
                  borderRadius: BorderRadius.circular(BCTokens.radiusChip),
                  child: Image.file(
                    File(path),
                    width: 40,
                    height: 40,
                    fit: BoxFit.cover,
                  ),
                )
              : const CircleAvatar(child: Icon(Icons.wallpaper)),
          title: Text(l10n.chatWallpaperTitle),
          subtitle: Text(
            path != null
                ? l10n.customImageSet
                : l10n.noWallpaperUsingBackgroundTint,
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _wallpaperBusy ? null : _pickWallpaper,
                icon: _wallpaperBusy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.image_outlined),
                label: Text(
                  path != null
                      ? l10n.changeWallpaper
                      : l10n.chooseWallpaperImage,
                ),
              ),
              if (path != null)
                OutlinedButton.icon(
                  onPressed: _wallpaperBusy ? null : _removeWallpaper,
                  icon: const Icon(Icons.delete_outline),
                  label: Text(l10n.removeWallpaperLabel),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(
            l10n.wallpaperAppliesImmediately,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPreviewCard() {
    final accent = _accent ?? _defaultAccent;
    final background = _chatBackground == 0
        ? Theme.of(context).colorScheme.surface
        : Color(_chatBackground);
    final l10n = L10n.of(context);
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.previewLabel,
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 12),
            Container(
              height: 72,
              decoration: BoxDecoration(
                color: background,
                borderRadius: BorderRadius.circular(BCTokens.radiusCard),
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Container(
                      width: 24,
                      height: 24,
                      decoration: BoxDecoration(
                        color: accent,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: accent,
                            borderRadius: BorderRadius.circular(BCTokens.radiusCard),
                          ),
                          child: Text(
                            l10n.sampleMessage,
                            style: TextStyle(
                              // Fixed on purpose: white text on the arbitrary swatch being previewed.
                              color: BCTokens.light.accInk,
                              fontSize: _fontSize,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Semantics(
          header: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.themeTitle),
              Text(
                l10n.personalizeYourLook,
                style: TextStyle(
                  fontSize: BCTokens.sizeBodySmall,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        actions: [
          // No Tooltip here on purpose — 'Restore default theme' just
          // restated the visible 'Reset theme' label, producing a second,
          // synonymous accessible name for the same control (device
          // accessibility-tree pass on the Android test device).
          TextButton(
            onPressed: _resetToDefault,
            child: Text(l10n.resetThemeTitle),
          ),
        ],
      ),
      body: ListView(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Text(
              l10n.personalizeHowBareChatLooks,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          _buildPreviewCard(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Tooltip(
              message: l10n.themeModesTooltip,
              child: Text(
                l10n.appearanceLabel,
                style: TextStyle(
                  fontSize: BCTokens.sizeBody,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          Tooltip(
            message: l10n.useLightColorsTooltip,
            child: ListTile(
              title: Text(l10n.lightTheme),
              subtitle: Text(l10n.alwaysLightTheme),
              leading: const Icon(Icons.light_mode),
              trailing: _mode == ThemeMode.light
                  ? const Icon(Icons.check)
                  : null,
              onTap: () => _setMode(ThemeMode.light),
            ),
          ),
          Tooltip(
            message: l10n.useDarkThemeTooltip,
            child: ListTile(
              title: Text(l10n.darkTheme),
              subtitle: Text(l10n.alwaysDarkTheme),
              leading: const Icon(Icons.dark_mode),
              trailing: _mode == ThemeMode.dark
                  ? const Icon(Icons.check)
                  : null,
              onTap: () => _setMode(ThemeMode.dark),
            ),
          ),
          Tooltip(
            message: l10n.followOSThemeTooltip,
            child: ListTile(
              title: Text(l10n.systemTheme),
              subtitle: Text(l10n.followOSSetting),
              leading: const Icon(Icons.brightness_auto),
              trailing: _mode == ThemeMode.system
                  ? const Icon(Icons.check)
                  : null,
              onTap: () => _setMode(ThemeMode.system),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 16, right: 16, bottom: 8),
            child: Text(
              l10n.systemFollowsOSExplanation,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 16, right: 16, bottom: 8),
            child: Text(
              l10n.darkModeUsesLessLightExplanation,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const Divider(),
          SwitchListTile(
            title: Text(l10n.oledDarkPureBlack),
            subtitle: Text(l10n.oledDarkModeDescription),
            value: _oled,
            onChanged: _setOled,
            secondary: const Icon(Icons.circle),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 16, right: 16, bottom: 8),
            child: Text(
              l10n.oledUsesPureBlackExplanation,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Tooltip(
            message: l10n.tighterSpacingTooltip,
            child: SwitchListTile(
              title: Text(l10n.compactModeLabel),
              subtitle: Text(l10n.tighterSpacingTooltip),
              value: _compact,
              onChanged: _setCompact,
              secondary: const Icon(Icons.space_bar),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text(
              l10n.accessibilityLabel,
              style: TextStyle(
                fontSize: BCTokens.sizeBody,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Tooltip(
            message: l10n.turnOffMotionEffectsTooltip,
            child: SwitchListTile(
              title: Text(l10n.reduceAnimationsLabel),
              subtitle: Text(l10n.lessMotionInUI),
              value: _reduceAnimations,
              onChanged: _setReduceAnimations,
              secondary: const Icon(Icons.motion_photos_off),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 16, right: 16, bottom: 8),
            child: Text(
              l10n.reducedMotionTurnsOffAnimations,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 16, right: 16, bottom: 8),
            child: Text(
              l10n.reducedMotionHelpsSomeUsers,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Tooltip(
              message: l10n.adjustMessageTextSizeTooltip,
              child: Text(
                l10n.fontSize,
                style: TextStyle(
                  fontSize: BCTokens.sizeBody,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.format_size),
            title: Text(l10n.messageFontSize),
            subtitle: Tooltip(
              message: l10n.messageFontSizeInPixelsTooltip,
              child: Text(
                l10n.fontSizePixels(
                  _fontSize % 1 == 0
                      ? '${_fontSize.toInt()}'
                      : _fontSize.toStringAsFixed(1),
                ),
              ),
            ),
            // Incidental fix, unrelated to any of this pass's assigned
            // requirements: ListTile constrains `trailing` to a fixed content
            // height (56px here) that this Slider+label Column's own
            // intrinsic height exceeds by 10px, producing a permanent
            // "RenderFlex overflowed by 10.0 pixels on the bottom" on every
            // build (reproducible with a single plain pump, not device- or
            // scale-specific) — found incidentally while adding REQ-THEME-025
            // coverage below on this same page, which needs to scroll past
            // this exact row. FittedBox scales the whole control down to fit
            // its slot rather than silently clipping it; nothing is removed.
            trailing: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 140,
                    child: BCHoverTip(
                      semanticsTooltip: true,
                      message: l10n.messageFontSize,
                      child: BCSlider(
                        value: _fontSize.clamp(11, 22),
                        min: 11,
                        max: 22,
                        divisions: 11,
                        label: _fontSize.toString(),
                        onChanged: _setFontSize,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      l10n.smallerLargerLabel,
                      style: TextStyle(
                        fontSize: BCTokens.sizeMeta,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 16, right: 16, bottom: 8),
            child: Text(
              l10n.previewMessagesLookLike,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 16, right: 16, bottom: 8),
            child: Text(
              l10n.fontSizePreviewShowsMessages,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 16, right: 16, bottom: 8),
            child: Text(
              l10n.fontSizeAffectsReadability,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          _buildAccentSection(),
          _buildChatBackgroundSection(),
          const Divider(),
          Padding(
            padding: const EdgeInsets.all(16),
            child: OutlinedButton.icon(
              onPressed: _resetToDefault,
              icon: const Icon(Icons.restart_alt),
              label: Text(l10n.resetToDefaultButton),
            ),
          ),
          // REQ-THEME-025 (FC #1572/#2589): customize appearance via a theme
          // file — export the current theme (accent, background, OLED,
          // compact, reduced-animations, font size, mode) to a JSON file, or
          // import one someone else exported (or you saved earlier on another
          // device).
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Tooltip(
              message: l10n.saveCurrentThemeToFileTooltip,
              child: Text(
                l10n.themeFileLabel,
                style: TextStyle(
                  fontSize: BCTokens.sizeBody,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                Tooltip(
                  message: l10n.saveCurrentThemeToJsonTooltip,
                  child: OutlinedButton.icon(
                    onPressed: _exportThemeBusy ? null : _exportTheme,
                    icon: const Icon(Icons.upload_file),
                    label: Text(l10n.exportThemeToFile),
                  ),
                ),
                BCHoverTip(
                  semanticsTooltip: true,
                  message: l10n.loadThemeFromJsonTooltip,
                  child: OutlinedButton.icon(
                    onPressed: _importThemeBusy ? null : _importTheme,
                    icon: const Icon(Icons.file_open),
                    label: Text(l10n.importThemeFromFile),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Text(
              l10n.themeSavedAutomatically,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Text(
              l10n.themeSavedLocally,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
