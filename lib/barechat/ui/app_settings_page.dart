// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_APP_SETTINGS_PAGE
/// purpose: The app settings screen: every app-level preference in one
/// place, plus the entry point to the agent key.
// END_APP_SETTINGS_PAGE
/// App settings hub — addresses 30+ FC issues in one place.
/// All values live in AppState (single source of truth).
/// Rows are generated from requirements/settings.xml (see kSettings).
import 'package:barechat/barechat/ui/store_choice.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show AppSettingsIds, AppSettingsKeys;
import 'package:barechat/barechat/agent/mcp/mcp_page.dart';
import 'package:barechat/barechat/agent/ui/agent_settings_page.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/bug_report_page.dart';
import 'package:barechat/barechat/ui/icon_map.dart';
import 'package:barechat/barechat/ui/setting_labels.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/config/app_config.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/utils/platform_infos.dart';
import 'package:barechat/barechat/ui/widgets/settings_shell.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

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
        leading: withHoverTooltip(l10n.back, Semantics(
          identifier: AppSettingsIds.back,
          button: true,
          label: l10n.back,
          tooltip: l10n.back,
          onTap: () => Navigator.of(context).maybePop(),
          excludeSemantics: true,
          child: IconButton(
            icon: const BCIcon(BCIcons.arrowL),
            tooltip: l10n.back,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        )),
        title: Semantics(header: true, child: Text(l10n.appSettingsTitle)),
      ),
      body: BCSettingsList(
        children: [
          BCSettingsCard(separated: true, children: [
            withSemanticsId(AppSettingsIds.agentSettingsTile, ListTile(
              key: AppSettingsKeys.agentSettingsTile,
              leading: const BCSettingsPlate(BCIcon(BCIcons.bot)),
              title: Text(l10n.agentSettingsTitle),
              subtitle: Text(l10n.agentSettingsSubtitle),
              onTap: () => Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => const AgentSettingsPage())),
            )),
            if (PlatformInfos.isDesktop)
              withSemanticsId(AppSettingsIds.agentMcpTile, ListTile(
                key: AppSettingsKeys.agentMcpTile,
                leading: const BCSettingsPlate(Icon(Icons.extension_outlined)),
                title: Text(l10n.agentMcpTitle),
                subtitle: Text(l10n.agentMcpSubtitle),
                onTap: () => Navigator.of(
                  context,
                ).push(MaterialPageRoute(builder: (_) => const McpPage())),
              )),
            for (final row in kSettings)
              if (row.page == 'settings')
                switch (row.type) {
                  'bool' => SwitchListTile(
                    title: Text(settingLabel(l10n, row)),
                    value: _app.boolOf(row.key),
                    onChanged: (v) => storeChoice(context, () => _app.setBool(row.key, v)),
                    secondary: BCSettingsPlate(BCIcon(bcIcon(row.icon))),
                  ),
                  'string' => withSemanticsId(AppSettingsIds.stringRow, ListTile(
                    title: Text(settingLabel(l10n, row)),
                    subtitle: Text(
                      _app.stringOf(row.key).isEmpty
                          ? l10n.settingNotSet
                          : _app.stringOf(row.key),
                    ),
                    leading: BCSettingsPlate(BCIcon(bcIcon(row.icon))),
                    trailing: const BCIcon(BCIcons.pencil),
                    onTap: () =>
                        _editStringSetting(row.key, settingLabel(l10n, row)),
                  )),
                  _ => BCSettingsSliderRow(
                    title: Text(settingLabel(l10n, row)),
                    leading: BCSettingsPlate(BCIcon(bcIcon(row.icon))),
                    slider: BCSlider(
                        value: _app.doubleOf(row.key),
                        min: row.min,
                        max: row.max,
                        divisions: row.divisions > 0 ? row.divisions : null,
                        label: _app.doubleOf(row.key).round().toString(),
                        onChanged: (v) => storeChoice(context, () => _app.setDouble(row.key, v)),
                      ),
                  ),
                },
          ]),
          BCSettingsCard(title: l10n.about, separated: true, children: [
            withSemanticsId(AppSettingsIds.clearRecentEmoji, ListTile(
              leading: const BCSettingsPlate(BCIcon(BCIcons.trashSweep)),
              title: Text(l10n.clearRecentEmoji),
              onTap: () async {
                await _app.clearRecentEmoji();
                if (!context.mounted) return;
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(SnackBar(content: Text(l10n.recentEmojiCleared)));
              },
            )),
            withSemanticsId(AppSettingsIds.clearRecentStickers, ListTile(
              leading: const BCSettingsPlate(BCIcon(BCIcons.spark)),
              title: Text(l10n.clearRecentStickers),
              onTap: () async {
                await _app.clearRecentStickers();
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(l10n.recentStickersCleared)),
                );
              },
            )),
            withSemanticsId(AppSettingsIds.about, ListTile(
              title: Text(l10n.appVersionLabel(_version ?? '…')),
              subtitle: Text(l10n.basedOnFluffyChat),
              leading: const BCSettingsPlate(BCIcon(BCIcons.info)),
              // REQ-SMALL-005: wires up PlatformInfos.showDialog — a correct,
              // already-existing dynamic-version About dialog that no settings
              // screen had ever actually called.
              onTap: () => PlatformInfos.showDialog(context),
            )),
            withSemanticsId(AppSettingsIds.sourceCode, ListTile(
              leading: const BCSettingsPlate(Icon(Icons.source_outlined)),
              title: Text(l10n.sourceCode),
              onTap: () => _openUrl(AppConfig.sourceCodeUrl),
            )),
            withSemanticsId(AppSettingsIds.bugReport, ListTile(
              leading: const BCSettingsPlate(Icon(Icons.bug_report_outlined)),
              title: Text(l10n.bugReportPageTitle),
              subtitle: Text(l10n.reportIssueDescription),
              onTap: () => Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => const BCBugReportPage())),
            )),
            if (AppConfig.websiteUrl.isNotEmpty)
              withSemanticsId(AppSettingsIds.website, ListTile(
                leading: const BCSettingsPlate(BCIcon(BCIcons.globe)),
                title: Text(l10n.website),
                onTap: () => _openUrl(AppConfig.websiteUrl),
              )),
          ]),
        ],
      ),
    );
  }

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
        content: withSemanticsId(AppSettingsIds.editStringField, TextField(
          controller: ctrl,
          decoration: const InputDecoration(),
          autofocus: true,
        )),
        actions: [
          withSemanticsId(AppSettingsIds.editCancel, TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(l10n.cancel),
          )),
          withSemanticsId(AppSettingsIds.editSave, FilledButton(
            onPressed: () async {
              await _app.setString(key, ctrl.text.trim());
              if (dialogContext.mounted) Navigator.of(dialogContext).pop();
            },
            child: Text(l10n.save),
          )),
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
