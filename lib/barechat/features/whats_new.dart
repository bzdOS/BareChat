// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/generated/release_notes.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/utils/platform_infos.dart';
import 'package:flutter/material.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// Release notes of [version]; empty when that version has none.
List<BcReleaseNote> releaseNotesFor(String version) =>
    kReleaseNotes[version] ?? const [];

/// The "What's New" entry of the settings screen. It is there only when the
/// installed version has release notes.
class WhatsNewButton extends StatefulWidget {
  const WhatsNewButton({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  State<WhatsNewButton> createState() => _WhatsNewButtonState();
}

class _WhatsNewButtonState extends State<WhatsNewButton> {
  final _version = PlatformInfos.getVersion();

  @override
  Widget build(BuildContext context) => FutureBuilder<String>(
    future: _version,
    builder: (context, snapshot) {
      if (releaseNotesFor(snapshot.data ?? '').isEmpty) {
        return const SizedBox.shrink();
      }
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: withSemanticsId(
            UserSettingsIds.whatsNew,
            OutlinedButton.icon(
              onPressed: widget.onPressed,
              icon: const Icon(Icons.new_releases_outlined),
              label: Text(L10n.of(context).userSettingsWhatsNew),
            ),
          ),
        ),
      );
    },
  );
}

/// What's New sheet: the release notes of the installed version, in Russian for
/// a Russian interface and in English otherwise (requirements/release_notes.xml).
class WhatsNewSheet extends StatefulWidget {
  const WhatsNewSheet({super.key});

  @override
  State<WhatsNewSheet> createState() => _WhatsNewSheetState();
}

class _WhatsNewSheetState extends State<WhatsNewSheet> {
  List<BcReleaseNote> _notes = const [];

  @override
  void initState() {
    super.initState();
    PlatformInfos.getVersion().then((version) {
      if (mounted) setState(() => _notes = releaseNotesFor(version));
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final russian = Localizations.localeOf(context).languageCode == 'ru';
    return Scaffold(
      appBar: AppBar(
        title: Semantics(
          header: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l10n.userSettingsWhatsNew),
              Text(
                l10n.whatsNewFeatureCount(_notes.length),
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
          withSemanticsId(
            WhatsNewIds.close,
            Semantics(
              button: true,
              label: l10n.whatsNewDismissTooltip,
              tooltip: l10n.whatsNewDismissTooltip,
              excludeSemantics: true,
              onTap: () => Navigator.pop(context),
              child: Tooltip(
                message: l10n.whatsNewDismissTooltip,
                child: IconButton(
                  icon: const BCIcon(BCIcons.x),
                  onPressed: () => Navigator.pop(context),
                ),
              ),
            ),
          ),
        ],
      ),
      body: withSemanticsId(
        WhatsNewIds.notes,
        ListView(
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Text(
                l10n.whatsNewInThisVersion,
                style: TextStyle(fontSize: 13, color: muted),
              ),
            ),
            for (final note in _notes)
              withSemanticsId(
                WhatsNewIds.note,
                ListTile(
                  leading: BCIcon(
                    BCIcons.checkCircle,
                    color: theme.colorScheme.primary,
                  ),
                  title: Text(russian ? note.ru : note.en),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
