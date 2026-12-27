// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/barechat/ui/widgets/settings_shell.dart
// purpose: the one look of the settings pages: the list of sections beside a
//   page in a wide window, the column, the card of a group and the icon plate.
// intent: only sections the app has a page for; a narrow window shows the page
//   alone, as before.
// END_AI_HEADER

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show SettingsNavIds;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_hover_tip.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// purpose: from this window width the sections stand beside the page.
const double settingsNavFrom = 1000;

/// purpose: width of the list of sections.
const double settingsNavWidth = 248;

/// purpose: a page of settings is not stretched past this.
const double settingsColumnWidth = 608;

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
    final sections = <(String, BCGlyph, String)>[
      ('', BCIcons.user, l10n.chatViewProfileItem),
      ('devices', BCIcons.devices, l10n.devices),
      ('notifications', BCIcons.bell, l10n.notifications),
      ('backup', BCIcons.cloud, l10n.chatBackup),
      ('theme', BCIcons.palette, l10n.appearanceLabel),
      ('media', BCIcons.album, l10n.mediaAndDisplay),
      ('platform', BCIcons.monitor, l10n.desktopSettings),
      ('downloads', BCIcons.download, l10n.downloads),
      ('app', BCIcons.sliders, l10n.appSettingsTitle),
    ];
    // one shape at every width: the page keeps its state on a resize
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (wide)
          Container(
            width: settingsNavWidth,
            decoration: BoxDecoration(
              color: p.bg1,
              border: Border(right: BorderSide(color: p.bd)),
            ),
            child: Material(
              color: p.transparent,
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: BCTokens.space8),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      BCTokens.space16,
                      BCTokens.space12,
                      BCTokens.space16,
                      BCTokens.space12,
                    ),
                    child: Semantics(
                      header: true,
                      child: Text(
                        l10n.settings,
                        style: TextStyle(
                          fontSize: BCTokens.sizeTitle,
                          fontWeight: FontWeight.w800,
                          color: p.ink,
                        ),
                      ),
                    ),
                  ),
                  for (final (route, icon, label) in sections)
                    _navRow(context, p, route, icon, label),
                ],
              ),
            ),
          )
        else
          const SizedBox.shrink(),
        Expanded(child: BCSettingsTheme(child: child)),
      ],
    );
  }

  Widget _navRow(
    BuildContext context,
    BCPalette p,
    String route,
    BCGlyph icon,
    String label,
  ) {
    final selected = route == section;
    return Stack(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: BCTokens.space8),
          child: withSemanticsId(
            SettingsNavIds.section,
            ListTile(
              dense: true,
              selected: selected,
              selectedTileColor: p.accSoft,
              selectedColor: p.acc2,
              iconColor: p.ink3,
              textColor: p.ink2,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(BCTokens.radiusButton),
              ),
              leading: BCIcon(icon, size: 18),
              title: Text(
                label,
                style: TextStyle(
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
              onTap: () => context.go(
                route.isEmpty ? '/bc/settings' : '/bc/settings/$route',
              ),
            ),
          ),
        ),
        if (selected)
          Positioned(
            left: 0,
            top: BCTokens.space10,
            bottom: BCTokens.space10,
            width: 3,
            child: ColoredBox(color: p.acc),
          ),
      ],
    );
  }
}

/// purpose: headings, rows and switches of a settings page, inside the shell
/// or opened over it. A phone keeps the platform's text sizes: the reference
/// density is for the desktop.
class BCSettingsTheme extends StatelessWidget {
  const BCSettingsTheme({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = BCPalette.of(context);
    final wide = MediaQuery.sizeOf(context).width >= settingsNavFrom;
    final base = Theme.of(context);
    final text = base.textTheme;
    return Theme(
      data: base.copyWith(
      appBarTheme: base.appBarTheme.copyWith(
        titleTextStyle: text.titleLarge?.copyWith(
          // long titles at a large system font must still fit a phone
          fontSize: wide ? BCTokens.sizeHeadline : BCTokens.sizeTitle,
          fontWeight: FontWeight.w800,
          color: p.ink,
        ),
      ),
      listTileTheme: base.listTileTheme.copyWith(
        iconColor: p.acc,
        titleTextStyle: text.bodyLarge?.copyWith(
          fontSize: wide ? BCTokens.sizeItemTitle : null,
          fontWeight: FontWeight.w600,
          color: p.ink,
        ),
        subtitleTextStyle: text.bodyMedium?.copyWith(
          fontSize: wide ? BCTokens.sizeBodySmall : null,
          color: p.ink2,
        ),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? p.accInk : p.ink3,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? p.acc : p.sur2,
        ),
        trackOutlineColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? p.acc : p.bd2,
        ),
      ),),
      child: child,
    );
  }
}

/// purpose: the scrolling column of a settings page.
class BCSettingsList extends StatelessWidget {
  BCSettingsList({super.key, required List<Widget> children})
    : _delegate = SliverChildListDelegate(children);

  BCSettingsList.builder({
    super.key,
    required int itemCount,
    required IndexedWidgetBuilder itemBuilder,
  }) : _delegate = SliverChildBuilderDelegate(
         itemBuilder,
         childCount: itemCount,
         addAutomaticKeepAlives: false,
       );

  final SliverChildDelegate _delegate;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        // the free width stays on the right and still scrolls the page
        final spare = box.maxWidth - settingsColumnWidth - BCTokens.space16;
        return ListView.custom(
          padding: EdgeInsets.fromLTRB(
            BCTokens.space16,
            BCTokens.space16,
            spare > BCTokens.space16 ? spare : BCTokens.space16,
            BCTokens.space16,
          ),
          childrenDelegate: _delegate,
        );
      },
    );
  }
}

/// purpose: a group of settings on a card with a border and a heading.
class BCSettingsCard extends StatelessWidget {
  const BCSettingsCard({
    super.key,
    required this.children,
    this.title,
    this.tooltip,
    this.separated = false,
    this.color,
  });

  final List<Widget> children;
  final String? title;
  final String? tooltip;

  /// A line between the rows, for a group that is rows and nothing else.
  final bool separated;

  /// The fill of a card that asks for attention or marks one row out.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = BCPalette.of(context);
    // a node of its own, as a Card has, and one per row, as a list gives:
    // two tooltips merged into one node orphan an overlay
    return withTooltipBoundary(Container(
      margin: const EdgeInsets.only(bottom: BCTokens.space12),
      decoration: BoxDecoration(
        color: color ?? p.sur,
        border: Border.all(color: p.bd),
        borderRadius: BorderRadius.circular(BCTokens.radiusCard),
      ),
      child: Material(
        color: p.transparent,
        child: Padding(
          padding: const EdgeInsets.all(BCTokens.space16),
          child: ListTileTheme.merge(
            contentPadding: EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (title != null) BCSettingsTitle(title!, tooltip: tooltip),
                for (final (i, child) in children.indexed) ...[
                  if (separated && i > 0) Divider(height: 1, color: p.bd),
                  withTooltipBoundary(child),
                ],
              ],
            ),
          ),
        ),
      ),
    ));
  }
}

/// purpose: the heading of a card.
class BCSettingsTitle extends StatelessWidget {
  const BCSettingsTitle(
    this.text, {
    super.key,
    this.textKey,
    this.tooltip,
    this.gap = BCTokens.space8,
  });

  final String text;
  final Key? textKey;
  final String? tooltip;

  /// Space under the heading; none when it shares a row with an icon.
  final double gap;

  @override
  Widget build(BuildContext context) {
    final label = Text(
      text,
      key: textKey,
      style: Theme.of(context).textTheme.titleSmall?.copyWith(
        fontSize: BCTokens.sizeItemTitle,
        fontWeight: FontWeight.w700,
        color: BCPalette.of(context).ink,
      ),
    );
    return Padding(
      padding: EdgeInsets.only(bottom: gap),
      child: Semantics(
        header: true,
        child: tooltip == null
            ? label
            : BCHoverTip(
                message: tooltip!,
                semanticsTooltip: true,
                child: label,
              ),
      ),
    );
  }
}

/// purpose: the soft square an icon of a settings row stands on.
class BCSettingsPlate extends StatelessWidget {
  const BCSettingsPlate(this.icon, {super.key});

  final Widget icon;

  @override
  Widget build(BuildContext context) {
    final p = BCPalette.of(context);
    return Container(
      width: 34,
      height: 34,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: p.accSoft,
        borderRadius: BorderRadius.circular(BCTokens.radiusButton),
      ),
      child: IconTheme.merge(
        data: IconThemeData(size: 18, color: p.acc),
        child: icon,
      ),
    );
  }
}

/// purpose: a row with a slider: beside the title while the title has room,
/// under it on a phone or with a large font.
class BCSettingsSliderRow extends StatelessWidget {
  const BCSettingsSliderRow({
    super.key,
    required this.leading,
    required this.title,
    required this.slider,
    this.value,
  });

  final Widget leading;
  final Widget title;
  final Widget slider;
  final Widget? value;

  /// The narrowest row that holds a title beside the slider at normal text.
  static const double _besideFrom = 420;

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(1);
    return LayoutBuilder(
      builder: (context, box) {
        final beside = box.maxWidth >= _besideFrom * scale;
        return ListTile(
          leading: leading,
          title: title,
          subtitle: beside
              ? value
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [?value, slider],
                ),
          trailing: beside ? SizedBox(width: 150, child: slider) : null,
        );
      },
    );
  }
}

/// purpose: the second line of a settings app bar: it wraps, never cuts.
class BCSettingsSubtitle extends StatelessWidget {
  const BCSettingsSubtitle(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    softWrap: true,
    overflow: TextOverflow.visible,
    style: TextStyle(
      fontSize: BCTokens.sizeBodySmall,
      fontWeight: FontWeight.w400,
      color: BCPalette.of(context).ink2,
    ),
  );
}

/// purpose: an app bar with a subtitle grows with a large system font.
double? settingsToolbarHeight(BuildContext context) {
  // the app bar clamps its title to this factor
  final scale = MediaQuery.textScalerOf(
    context,
  ).clamp(maxScaleFactor: 1.34).scale(1);
  return scale > 1 ? 80 * scale : null;
}
