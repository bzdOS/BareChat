// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/ui/agent_settings_page.dart';
import 'package:barechat/barechat/ui/add_account.dart';
import 'package:barechat/barechat/ui/app_settings_page.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show LocalHomeIds, LocalHomeKeys;
import 'package:barechat/barechat/ui/utils.dart' show withSemanticsId;
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/utils/platform_infos.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// The discover tab of the shell without an account: the directory of public
/// rooms is read through a Matrix account, so it says so and offers to add one.
class BCLocalDirectory extends StatelessWidget {
  const BCLocalDirectory({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: Semantics(header: true, child: Text(l10n.discover)),
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  BCIcon(
                    BCIcons.compass,
                    size: 64,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(height: 16),
                  withSemanticsId(
                    LocalHomeIds.localDirectoryNote,
                    Text(
                      l10n.localDirectoryNote,
                      key: LocalHomeKeys.localDirectoryNote,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  withSemanticsId(
                    LocalHomeIds.localDirectoryAddAccount,
                    FilledButton.icon(
                      key: LocalHomeKeys.localDirectoryAddAccount,
                      onPressed: () => context.push(addAccountRoute),
                      icon: const BCIcon(BCIcons.userPlus),
                      label: Text(l10n.addAccount),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The settings tab of the shell without an account: what needs none (the
/// agent's key, the app's own settings, the version) and the way to an account.
class BCLocalSettings extends StatelessWidget {
  /// Test seam: the agent's store (the app's own when null).
  final AgentStore? store;
  const BCLocalSettings({super.key, this.store});

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    void push(Widget page) =>
        Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: Semantics(header: true, child: Text(l10n.settings)),
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          children: [
            withSemanticsId(
              LocalHomeIds.localSettingsAddAccount,
              ListTile(
                key: LocalHomeKeys.localSettingsAddAccount,
                leading: const BCIcon(BCIcons.userPlus),
                title: Text(l10n.addAccount),
                subtitle: Text(l10n.localHomeAddAccountHint),
                onTap: () => context.push(addAccountRoute),
              ),
            ),
            const Divider(),
            withSemanticsId(
              LocalHomeIds.localSettingsAgent,
              ListTile(
                key: LocalHomeKeys.localSettingsAgent,
                leading: const BCIcon(BCIcons.bot),
                title: Text(l10n.agentSettingsTitle),
                onTap: () => push(AgentSettingsPage(store: store)),
              ),
            ),
            withSemanticsId(
              LocalHomeIds.localSettingsApp,
              ListTile(
                key: LocalHomeKeys.localSettingsApp,
                leading: const BCIcon(BCIcons.sliders),
                title: Text(l10n.appSettingsTitle),
                onTap: () => push(const BCAppSettings()),
              ),
            ),
            withSemanticsId(
              LocalHomeIds.localSettingsAbout,
              ListTile(
                key: LocalHomeKeys.localSettingsAbout,
                leading: const BCIcon(BCIcons.info),
                title: Text(l10n.about),
                onTap: () => PlatformInfos.showDialog(context),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
