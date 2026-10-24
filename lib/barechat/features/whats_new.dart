// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/generated/features.g.dart';
import 'package:barechat/barechat/ui/icon_map.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';

/// What's New sheet — lists features shipped in the current build's version
/// (codegen, see kFeatures, generated newest-first from
/// requirements/features.xml). Only the newest version group is shown: older
/// entries stay in kFeatures as a historical record but are not "new" any
/// more, so they must not be displayed here.
class WhatsNewSheet extends StatelessWidget {
  const WhatsNewSheet({super.key});

  /// Features belonging to the most recent version group in kFeatures
  /// (the list is generated newest-first, so the first entry's version is
  /// the current one).
  static List<BcFeature> get _currentVersionFeatures {
    if (kFeatures.isEmpty) return const [];
    final latestVersion = kFeatures.first.version;
    return kFeatures.where((f) => f.version == latestVersion).toList();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final features = _currentVersionFeatures;
    return Scaffold(
      appBar: AppBar(
        title: Semantics(
          header: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l10n.userSettingsWhatsNew),
              Text(
                l10n.whatsNewFeatureCount(features.length),
                style: TextStyle(fontSize: 12, color: muted),
              ),
            ],
          ),
        ),
        actions: [
          // REQ-THEME-036: bare `Tooltip(child: IconButton(...))` (IconButton's
          // own `tooltip:` left unset) puts the tooltip text on a separate
          // ancestor node from the button's actionable one, leaving the
          // close button itself with neither label nor tooltip — measured
          // 2026-08-27 as one of two single-screen unlabeledActionable
          // nodes outside chat_view/chat_input. `excludeSemantics: true`
          // collapses the subtree into one real-labeled node without
          // touching the visual hover tooltip or keyboard activation.
          Semantics(
            button: true,
            label: l10n.whatsNewDismissTooltip,
            tooltip: l10n.whatsNewDismissTooltip,
            excludeSemantics: true,
            child: Tooltip(
              message: l10n.whatsNewDismissTooltip,
              child: IconButton(
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(context),
              ),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Text(
              l10n.whatsNewInThisVersion,
              style: TextStyle(fontSize: 13, color: muted),
            ),
          ),
          for (final f in features)
            ListTile(
              leading: Icon(bcIcon(f.icon), color: theme.colorScheme.primary),
              title: Text(f.title),
              subtitle: Text(
                f.description,
                style: const TextStyle(fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }
}
