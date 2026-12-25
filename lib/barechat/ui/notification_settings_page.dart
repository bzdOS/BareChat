// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_NOTIFICATION_SETTINGS
/// purpose: Centralized notification settings — sound, delivery timing,
/// noisy-event toggles (#2251/#3130/#566/#2914), and (Android) which
/// UnifiedPush provider carries notifications (#2250/#2268/#2851/#3212/#3231).
/// Complements the per-room override in room_settings.dart.
// END_NOTIFICATION_SETTINGS
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/store_choice.dart';
import 'dart:io';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/icon_map.dart';
import 'package:barechat/barechat/ui/setting_labels.dart';
import 'package:barechat/barechat/ui/utils.dart' show BCSlider;
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/widgets/settings_shell.dart';
import 'package:flutter/material.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

class BCNotificationSettings extends StatefulWidget {
  const BCNotificationSettings({super.key});
  @override
  State<BCNotificationSettings> createState() => _BCNotificationSettingsState();
}

class _BCNotificationSettingsState extends State<BCNotificationSettings> {
  final AppState _app = AppState();
  String? _currentDistributor;
  List<String> _distributors = const [];
  bool _loadingDistributors = false;

  @override
  void initState() {
    super.initState();
    _app.addListener(_onChanged);
    if (Platform.isAndroid) _loadDistributors();
  }

  @override
  void dispose() {
    _app.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _loadDistributors() async {
    setState(() => _loadingDistributors = true);
    try {
      final current = await _app.push.currentDistributor();
      final all = await _app.push.availableDistributors();
      if (!mounted) return;
      setState(() {
        _currentDistributor = current;
        _distributors = all;
        _loadingDistributors = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingDistributors = false);
    }
  }

  Future<void> _pickDistributor() async {
    if (_distributors.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).noUnifiedPushProviderFound)),
      );
      return;
    }
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final d in _distributors)
                ListTile(
                  title: Text(d),
                  trailing: d == _currentDistributor
                      ? const BCIcon(BCIcons.checkCircle)
                      : null,
                  onTap: () => Navigator.pop(ctx, d),
                ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || choice == null || choice == _currentDistributor) return;
    final was = _currentDistributor;
    setState(() => _currentDistributor = choice);
    final chosen = await storeChoice(
      context,
      () async {
        await _app.push.chooseDistributor(choice);
        return true;
      },
      revert: () {
        if (mounted) setState(() => _currentDistributor = was);
      },
    );
    if (!chosen || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(L10n.of(context).usingProviderForPush(choice))),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Scaffold(
      appBar: AppBar(
        title: Semantics(header: true, child: Text(l10n.notifications)),
      ),
      body: BCSettingsList(
        children: [
          BCSettingsCard(separated: true, children: [
            for (final row in kSettings)
              if (row.page == 'notifications')
                switch (row.type) {
                  'bool' => SwitchListTile(
                    title: Text(settingLabel(l10n, row)),
                    value: _app.boolOf(row.key),
                    onChanged: (v) => storeChoice(context, () => _app.setBool(row.key, v)),
                    secondary: BCSettingsPlate(BCIcon(bcIcon(row.icon))),
                  ),
                  _ => ListTile(
                    leading: BCSettingsPlate(BCIcon(bcIcon(row.icon))),
                    title: Text(settingLabel(l10n, row)),
                    subtitle: BCSlider(
                      value: _app.doubleOf(row.key),
                      min: row.min,
                      max: row.max,
                      divisions: row.divisions > 0 ? row.divisions : null,
                      label: '${_app.doubleOf(row.key).round()}s',
                      onChanged: (v) => storeChoice(context, () => _app.setDouble(row.key, v)),
                    ),
                  ),
                },
          ]),
          BCSettingsCard(title: l10n.sound, children: [
            ListTile(
              leading: const BCSettingsPlate(BCIcon(BCIcons.volume)),
              title: Text(l10n.notificationSound),
              subtitle: Text(l10n.notificationSoundDescription),
              trailing: DropdownButton<String>(
                icon: const BCIcon(BCIcons.chevD),
                value: _app.notificationSound,
                items: [
                  DropdownMenuItem(
                    value: 'default',
                    child: Text(l10n.notificationSoundDefault),
                  ),
                  // REQ-PUSH-003: a real, bundled tone distinct from the
                  // platform default (assets/sounds/notification.ogg /
                  // android res/raw/notification_chime.ogg /
                  // ios/Runner/notification.caf) — not just a second name for
                  // the same system sound.
                  DropdownMenuItem(
                    value: 'chime',
                    child: Text(l10n.notificationSoundChime),
                  ),
                  DropdownMenuItem(
                    value: 'silent',
                    child: Text(l10n.notificationSoundSilent),
                  ),
                ],
                onChanged: (v) {
                  if (v != null) {
                    storeChoice(context, () => _app.setNotificationSound(v));
                  }
                },
              ),
            ),
          ]),
          if (Platform.isAndroid)
          BCSettingsCard(title: l10n.pushProvider, children: [
            ListTile(
              leading: const BCSettingsPlate(BCIcon(BCIcons.refresh)),
              title: Text(l10n.unifiedPushProvider),
              subtitle: Text(
                _currentDistributor ??
                    (_loadingDistributors
                        ? l10n.checkingEllipsis
                        : l10n.noProviderSelectedAutoPicked),
              ),
              trailing: TextButton(
                onPressed: _pickDistributor,
                child: Text(l10n.change),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: BCTokens.space8),
              child: Text(
                l10n.pushProviderExplanation,
                style: TextStyle(fontSize: 12, color: muted),
              ),
            ),
          ]),
        ],
      ),
    );
  }
}
