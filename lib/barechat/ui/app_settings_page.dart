// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// App settings hub — addresses 30+ FC issues in one place.
/// All values live in AppState (single source of truth).
/// Rows are generated from requirements/settings.xml (see kSettings).
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/bug_report_page.dart';
import 'package:barechat/barechat/ui/icon_map.dart';
import 'package:barechat/barechat/ui/setting_labels.dart';
import 'package:barechat/config/app_config.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/utils/platform_infos.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

class BCAppSettings extends StatefulWidget {
  const BCAppSettings({super.key});
  @override
  State<BCAppSettings> createState() => _BCAppSettingsState();
}

class _BCAppSettingsState extends State<BCAppSettings> {
  final AppState _app = AppState();
  // REQ-PLAT-036/REQ-SMALL-005: real, dynamically-derived version
  // (PackageInfo, sourced from pubspec.yaml at build time) rather than a
  // hardcoded literal that would silently go stale on every version bump
  // (FC #2493/#2509). Null while [PlatformInfos.getVersion] is still
  // resolving, so the very first frame never shows a wrong number.
  String? _version;

  @override
  void initState() {
    super.initState();
    _app.addListener(_onChanged);
    PlatformInfos.getVersion().then((v) {
      if (mounted) setState(() => _version = v);
    });
  }

  @override
  void dispose() {
    _app.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        leading: Semantics(
          button: true,
          label: l10n.back,
          tooltip: l10n.back,
          onTap: () => Navigator.of(context).maybePop(),
          excludeSemantics: true,
          child: IconButton(
            icon: const Icon(Icons.arrow_back),
            tooltip: l10n.back,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ),
        title: Semantics(header: true, child: Text(l10n.appSettingsTitle)),
      ),
      body: ListView(
        children: [
          for (final row in kSettings)
            if (row.page == 'settings')
              switch (row.type) {
                'bool' => SwitchListTile(
                  title: Text(settingLabel(l10n, row)),
                  value: _app.boolOf(row.key),
                  onChanged: (v) => _app.setBool(row.key, v),
                  secondary: Icon(bcIcon(row.icon)),
                ),
                'string' => ListTile(
                  title: Text(settingLabel(l10n, row)),
                  subtitle: Text(
                    _app.stringOf(row.key).isEmpty
                        ? l10n.settingNotSet
                        : _app.stringOf(row.key),
                  ),
                  leading: Icon(bcIcon(row.icon)),
                  trailing: const Icon(Icons.edit),
                  onTap: () =>
                      _editStringSetting(row.key, settingLabel(l10n, row)),
                ),
                _ => ListTile(
                  title: Text(settingLabel(l10n, row)),
                  leading: Icon(bcIcon(row.icon)),
                  trailing: SizedBox(
                    width: 150,
                    child: Slider(
                      value: _app.doubleOf(row.key),
                      min: row.min,
                      max: row.max,
                      divisions: row.divisions > 0 ? row.divisions : null,
                      label: _app.doubleOf(row.key).round().toString(),
                      onChanged: (v) => _app.setDouble(row.key, v),
                    ),
                  ),
                ),
              },
          _section(l10n.about),
          ListTile(
            leading: const Icon(Icons.delete_sweep),
            title: Text(l10n.clearRecentEmoji),
            onTap: () async {
              await _app.clearRecentEmoji();
              if (!context.mounted) return;
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: Text(l10n.recentEmojiCleared)));
            },
          ),
          ListTile(
            leading: const Icon(Icons.auto_awesome),
            title: Text(l10n.clearRecentStickers),
            onTap: () async {
              await _app.clearRecentStickers();
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(l10n.recentStickersCleared)),
              );
            },
          ),
          ListTile(
            title: Text(l10n.appVersionLabel(_version ?? '…')),
            subtitle: Text(l10n.basedOnFluffyChat),
            leading: const Icon(Icons.info),
            // REQ-SMALL-005: wires up PlatformInfos.showDialog — a correct,
            // already-existing dynamic-version About dialog that no settings
            // screen had ever actually called.
            onTap: () => PlatformInfos.showDialog(context),
          ),
          ListTile(
            leading: const Icon(Icons.source),
            title: Text(l10n.sourceCode),
            onTap: () => _openUrl(AppConfig.sourceCodeUrl),
          ),
          ListTile(
            leading: const Icon(Icons.bug_report),
            title: Text(l10n.bugReportPageTitle),
            subtitle: Text(l10n.reportIssueDescription),
            onTap: () => Navigator.of(
              context,
            ).push(MaterialPageRoute(builder: (_) => const BCBugReportPage())),
          ),
          if (AppConfig.websiteUrl.isNotEmpty)
            ListTile(
              leading: const Icon(Icons.public),
              title: Text(l10n.website),
              onTap: () => _openUrl(AppConfig.websiteUrl),
            ),
        ],
      ),
    );
  }

  Widget _section(String t) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
    child: Text(
      t,
      style: Theme.of(context).textTheme.labelLarge?.copyWith(
        fontWeight: FontWeight.w600,
        color: Theme.of(context).colorScheme.primary,
      ),
    ),
  );

  /// REQ-CALL-003: edit a generated `type="string"` setting (e.g. Jitsi
  /// domain, TURN server URL/credentials) — mirrors the "custom homeserver
  /// list" text-field dialog pattern already used for
  /// `AppSettings.homeserverListUrl` in login.dart.
  Future<void> _editStringSetting(String key, String label) async {
    final ctrl = TextEditingController(text: _app.stringOf(key));
    final l10n = L10n.of(context);
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(label),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(border: OutlineInputBorder()),
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () async {
              await _app.setString(key, ctrl.text.trim());
              if (dialogContext.mounted) Navigator.of(dialogContext).pop();
            },
            child: Text(l10n.save),
          ),
        ],
      ),
    );
  }

  Future<void> _openUrl(String url) async {
    final uri = Uri.parse(url);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }
}
