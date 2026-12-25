// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_PLATFORM_SETTINGS
/// purpose: Desktop platform settings — cursor blink, window appearance.
// END_PLATFORM_SETTINGS
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/store_choice.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/features/auto_hide_titlebar.dart';
import 'package:barechat/barechat/features/window_theme.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/config/app_config.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/utils/platform_infos.dart';
import 'package:barechat/barechat/ui/widgets/settings_shell.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

class BCPlatformSettings extends StatefulWidget {
  const BCPlatformSettings({super.key});
  @override
  State<BCPlatformSettings> createState() => _BCPlatformSettingsState();
}

class _BCPlatformSettingsState extends State<BCPlatformSettings> {
  final AppState _app = AppState();
  // REQ-PLAT-036: real, dynamically-derived version instead of a hardcoded
  // literal that would silently go stale on every version bump (FC
  // #2493/#2509) — see app_settings_page.dart for the identical pattern.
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
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Scaffold(
      appBar: AppBar(
        title: Semantics(
          header: true,
          child: Tooltip(
            message: l10n.platformSettingsTooltip,
            child: Text(l10n.desktopSettings),
          ),
        ),
      ),
      body: BCSettingsList(
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: BCTokens.space4),
            child: Text(
              l10n.settingsSpecificToThisDevice,
              style: TextStyle(fontSize: 13, color: muted),
            ),
          ),
          Padding(
            padding: EdgeInsets.zero,
            child: Text(
              l10n.changesApplyImmediately,
              style: TextStyle(fontSize: 13, color: muted),
            ),
          ),
          const SizedBox(height: BCTokens.space12),
          BCSettingsCard(separated: true, children: [
            SwitchListTile(
              title: Text(l10n.oledDarkMode),
              subtitle: Text(l10n.oledDarkModeDescription),
              value: _app.boolOf(SettingKeys.oledMode),
              onChanged: (v) => storeChoice(context, () => _app.setBool(SettingKeys.oledMode, v)),
              secondary: const BCSettingsPlate(BCIcon(BCIcons.moon)),
            ),
            ListTile(
              leading: const BCSettingsPlate(BCIcon(BCIcons.palette)),
              title: Text(l10n.windowTheme),
              subtitle: Text(l10n.windowThemeDescription),
              // REQ-PLAT-005: real, not a no-op — persists the choice and
              // applies it immediately to the native GTK window chrome (see
              // WindowTheme.apply's doc for exactly what "applies" means).
              trailing: DropdownButton<String>(
                icon: const BCIcon(BCIcons.chevD),
                value: _app.stringOf(SettingKeys.windowTheme),
                items: [
                  DropdownMenuItem(
                    value: 'system',
                    child: Text(l10n.systemTheme),
                  ),
                  DropdownMenuItem(value: 'dark', child: Text(l10n.darkTheme)),
                  DropdownMenuItem(value: 'light', child: Text(l10n.lightTheme)),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  final was = _app.stringOf(SettingKeys.windowTheme);
                  storeChoice(
                    context,
                    () => _app.setString(SettingKeys.windowTheme, v),
                    revert: () => WindowTheme.apply(was),
                  );
                  WindowTheme.apply(v);
                },
              ),
            ),
            SwitchListTile(
              title: Text(l10n.autoHideTitleBar),
              subtitle: Text(l10n.autoHideTitleBarDescription),
              // REQ-PLAT-005: real, not a no-op — persists the choice and
              // applies it immediately to the native GTK window chrome (see
              // AutoHideTitlebar.apply's doc for exactly what "applies" means).
              value: _app.boolOf(SettingKeys.autoHideTitlebar),
              onChanged: (v) {
                storeChoice(
                  context,
                  () => _app.setBool(SettingKeys.autoHideTitlebar, v),
                  revert: () => AutoHideTitlebar.apply(!v),
                );
                AutoHideTitlebar.apply(v);
              },
              secondary: const BCSettingsPlate(BCIcon(BCIcons.expand)),
            ),
          ]),
          BCSettingsCard(separated: true, children: [
            ListTile(
              leading: const BCSettingsPlate(BCIcon(BCIcons.info)),
              title: Text(l10n.someChangesRequireRestart),
              subtitle: Text(l10n.restartToApplyChanges),
            ),
            ListTile(
              leading: const BCSettingsPlate(BCIcon(BCIcons.fleet)),
              title: Text(l10n.settingsStoredPerAccount),
              subtitle: Text(l10n.changesApplyToActiveAccountOnly),
            ),
            ListTile(
              leading: const BCSettingsPlate(Icon(Icons.bug_report_outlined)),
              title: Text(l10n.reportDesktopIssue),
              onTap: () => _openUrl(AppConfig.supportUrl),
            ),
          ]),
          BCSettingsCard(
            title: l10n.about,
            tooltip: l10n.aboutBareChatTooltip,
            children: [
              Tooltip(
                message: l10n.appVersionTooltip,
                child: ListTile(
                  leading: const BCSettingsPlate(BCIcon(BCIcons.info)),
                  title: Text(l10n.appVersionLabel(_version ?? '…')),
                  subtitle: Text(l10n.basedOnFluffyChat),
                ),
              ),
            ],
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
