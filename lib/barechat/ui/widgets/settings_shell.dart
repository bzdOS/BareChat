// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/barechat/ui/widgets/settings_shell.dart
// purpose: the list of settings sections beside a settings page in a wide
//   window, and the bordered card a group of settings sits on.
// intent: only sections the app has a page for; a narrow window shows the page
//   alone, as before.
// END_AI_HEADER

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show SettingsNavIds;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

/// purpose: from this window width the sections stand beside the page.
const double settingsNavFrom = 1000;

class BCSettingsShell extends StatelessWidget {
  const BCSettingsShell({
    super.key,
    required this.section,
    required this.child,
  });

  /// The route under /bc/settings; empty for the profile page.
  final String section;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final p = BCPalette.of(context);
    final wide = MediaQuery.sizeOf(context).width >= settingsNavFrom;
    final sections = <(String, IconData, String)>[
      ('', Icons.person_outline, l10n.chatViewProfileItem),
      ('devices', Icons.devices, l10n.devices),
      ('notifications', Icons.notifications_outlined, l10n.notifications),
      ('backup', Icons.cloud_outlined, l10n.chatBackup),
      ('theme', Icons.palette_outlined, l10n.appearanceLabel),
      ('media', Icons.perm_media_outlined, l10n.mediaAndDisplay),
      ('platform', Icons.desktop_windows, l10n.desktopSettings),
      ('downloads', Icons.download_outlined, l10n.downloads),
      ('story-visibility', Icons.auto_stories_outlined, l10n.whoCanViewMyStory),
      ('app', Icons.tune, l10n.appSettingsTitle),
    ];
    // one shape at every width: the page keeps its state on a resize
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (wide)
          Container(
            width: 240,
            decoration: BoxDecoration(
              color: p.bg1,
              border: Border(right: BorderSide(color: p.bd)),
            ),
            child: Material(
              color: p.transparent,
              child: ListView(
                padding: const EdgeInsets.all(8),
                children: [
                  for (final (route, icon, label) in sections)
                    withSemanticsId(
                      SettingsNavIds.section,
                      ListTile(
                        dense: true,
                        selected: route == section,
                        selectedTileColor: p.accSoft,
                        selectedColor: p.acc2,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            BCTokens.radiusRow,
                          ),
                        ),
                        leading: Icon(icon, size: 18),
                        title: Text(label),
                        onTap: () => context.go(
                          route.isEmpty
                              ? '/bc/settings'
                              : '/bc/settings/$route',
                        ),
                      ),
                    ),
                ],
              ),
            ),
          )
        else
          const SizedBox.shrink(),
        Expanded(child: child),
      ],
    );
  }
}

/// purpose: a group of settings on a card with a border.
class BCSettingsCard extends StatelessWidget {
  const BCSettingsCard({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final p = BCPalette.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: p.sur,
        border: Border.all(color: p.bd),
        borderRadius: BorderRadius.circular(BCTokens.radiusCard),
      ),
      child: Material(
        color: p.transparent,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
    );
  }
}
