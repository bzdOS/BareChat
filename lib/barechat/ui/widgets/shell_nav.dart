// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_SHELL_NAV
// purpose: The two navigation surfaces of design system 0.9: the 64 px rail on
//   wide windows and the bottom tab bar on phones.
// intent: Both list the same destinations (chats, hub, discover, settings); the
//   rail shows icons with the name as tooltip and accessible name, the phone
//   tabs write the name under the icon. Both read
//   every colour from BCPalette.of(context) so both themes follow the tokens,
//   and carry the AppShellIds semantics identifiers scenarios look controls up by.
// contract: ShellRail and ShellTabBar only report a tap through onSelect; the
//   caller decides whether that navigates. The active destination is marked
//   selected in semantics.
// END_SHELL_NAV
import 'dart:async';

import 'dart:math' as math;

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show AppShellIds, AppShellKeys;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';

enum ShellTab { chats, hub, directory, settings }

extension on ShellTab {
  BCGlyph get icon => switch (this) {
    ShellTab.chats => BCIcons.chat,
    ShellTab.hub => BCIcons.hubd,
    ShellTab.directory => BCIcons.compass,
    ShellTab.settings => BCIcons.sliders,
  };

  String label(L10n l10n) => switch (this) {
    ShellTab.chats => l10n.chats,
    ShellTab.hub => l10n.agentHubOverviewTitle,
    ShellTab.directory => l10n.discover,
    ShellTab.settings => l10n.settings,
  };
}

String shellTabLocation(ShellTab tab) => switch (tab) {
  ShellTab.chats => '/bc/rooms',
  // the hub always has a body in the shell: it is never reached by a route
  ShellTab.hub => '/bc/rooms',
  ShellTab.directory => '/bc/directory',
  ShellTab.settings => '/bc/settings',
};

class _ShellDestination extends StatelessWidget {
  final ShellTab tab;
  final bool selected;
  final String id;
  final Key widgetKey;
  final ValueChanged<ShellTab> onSelect;
  final double width;
  final double height;

  /// The name written under the icon (phone tabs).
  final bool captioned;

  const _ShellDestination({
    required this.tab,
    required this.selected,
    required this.id,
    required this.widgetKey,
    required this.onSelect,
    required this.width,
    required this.height,
    this.captioned = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = BCPalette.of(context);
    // the hub keeps its own colour, as in the design
    final accent = tab == ShellTab.hub ? p.blue : p.acc;
    final soft = tab == ShellTab.hub ? p.blueSoft : p.accSoft;
    final color = selected ? accent : p.ink3;
    final label = tab.label(L10n.of(context));
    final corner = BorderRadius.circular(BCTokens.radiusRow);
    final mark = DecoratedBox(
      decoration: BoxDecoration(
        color: selected ? soft : p.transparent,
        borderRadius: corner,
      ),
      child: SizedBox(
        width: 44,
        height: captioned ? 28 : 44,
        child: Center(child: BCIcon(tab.icon, size: 22, color: color)),
      ),
    );
    final button = InkWell(
      key: widgetKey,
      onTap: () => onSelect(tab),
      borderRadius: corner,
      child: SizedBox(
        width: width,
        height: height,
        child: captioned
            ? Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  mark,
                  const SizedBox(height: 2),
                  MediaQuery.withClampedTextScaling(
                    // the bar has one height; past this the word would not fit
                    maxScaleFactor: 1.3,
                    child: LayoutBuilder(
                      builder: (context, box) {
                        final style = BCTokens.caption.copyWith(
                          fontSize: BCTokens.sizeMeta,
                          letterSpacing: 0,
                          fontWeight: selected
                              ? FontWeight.w700
                              : FontWeight.w500,
                          color: color,
                        );
                        return Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textScaler: TextScaler.noScaling,
                          style: style.copyWith(
                            fontSize: _captionSize(
                              context,
                              label,
                              style,
                              box.maxWidth,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              )
            : Stack(
                alignment: Alignment.center,
                children: [
                  mark,
                  if (selected)
                    PositionedDirectional(
                      start: 0,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: accent,
                          borderRadius: BorderRadius.circular(
                            BCTokens.radiusChip,
                          ),
                        ),
                        child: const SizedBox(width: 3, height: 28),
                      ),
                    ),
                ],
              ),
      ),
    );
    final node = Semantics(
      button: true,
      selected: selected,
      label: captioned ? null : label,
      child: button,
    );
    return captioned
        ? withSemanticsId(id, node)
        : withSemanticsIdAndTooltip(id, label, node);
  }
}

/// The size of the word under a tab: as large as the system asks while it fits
/// [maxWidth], and never smaller than the design's [style].
double _captionSize(
  BuildContext context,
  String label,
  TextStyle style,
  double maxWidth,
) {
  final base = style.fontSize!;
  final wanted = MediaQuery.textScalerOf(context).scale(base);
  final painter = TextPainter(
    text: TextSpan(
      text: label,
      style: DefaultTextStyle.of(
        context,
      ).style.merge(style.copyWith(fontSize: wanted)),
    ),
    textDirection: Directionality.of(context),
    maxLines: 1,
  )..layout();
  final over = painter.width / maxWidth;
  painter.dispose();
  return over > 1 ? math.max(base, (wanted / over).floorToDouble()) : wanted;
}

/// The wide-window rail: the account on top, then chats, hub and discover;
/// settings at the bottom.
class ShellRail extends StatelessWidget {
  static const double width = 64;

  final ShellTab current;
  final ValueChanged<ShellTab> onSelect;

  /// The "new chat" button at the top; hidden when null.
  final VoidCallback? onNewChat;

  const ShellRail({
    super.key,
    required this.current,
    required this.onSelect,
    this.onNewChat,
  });

  @override
  Widget build(BuildContext context) {
    final p = BCPalette.of(context);
    Widget item(ShellTab t, String id, Key k) => _ShellDestination(
      tab: t,
      selected: t == current,
      id: id,
      widgetKey: k,
      onSelect: onSelect,
      width: width,
      height: 54,
    );
    return SizedBox(
      width: width,
      child: Material(
        color: p.bg1,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(right: BorderSide(color: p.bd)),
          ),
          child: SafeArea(
            right: false,
            child: withContainerSemanticsId(AppShellIds.rail, Column(
              key: AppShellKeys.rail,
              children: [
                const SizedBox(height: 12),
                _RailAvatar(
                  selected: current == ShellTab.settings,
                  onTap: () => onSelect(ShellTab.settings),
                ),
                const SizedBox(height: 12),
                if (onNewChat != null) ...[
                  _RailNewChat(onTap: onNewChat!),
                  const SizedBox(height: 8),
                ],
                item(
                  ShellTab.chats,
                  AppShellIds.railChats,
                  AppShellKeys.railChats,
                ),
                item(ShellTab.hub, AppShellIds.railHub, AppShellKeys.railHub),
                item(
                  ShellTab.directory,
                  AppShellIds.railDirectory,
                  AppShellKeys.railDirectory,
                ),
                const Spacer(),
                item(
                  ShellTab.settings,
                  AppShellIds.railSettings,
                  AppShellKeys.railSettings,
                ),
                const SizedBox(height: 12),
              ],
            )),
          ),
        ),
      ),
    );
  }
}

/// Round accent button at the top of the rail; the host decides what a tap does.
class _RailNewChat extends StatelessWidget {
  final VoidCallback onTap;
  const _RailNewChat({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = BCPalette.of(context);
    final label = L10n.of(context).chatListNewDmMenuItem;
    return withSemanticsIdAndTooltip(
      AppShellIds.railNewChat,
      label,
      IconButton(
        key: AppShellKeys.railNewChat,
        onPressed: onTap,
        tooltip: label,
        style: IconButton.styleFrom(
          backgroundColor: p.acc,
          foregroundColor: p.accInk,
          minimumSize: const Size(44, 44),
        ),
        icon: const BCIcon(BCIcons.pencil, size: 22),
      ),
    );
  }
}

/// Own avatar at the bottom of the rail; a tap opens the settings tab.
class _RailAvatar extends StatefulWidget {
  final bool selected;
  final VoidCallback onTap;
  const _RailAvatar({required this.selected, required this.onTap});

  @override
  State<_RailAvatar> createState() => _RailAvatarState();
}

class _RailAvatarState extends State<_RailAvatar> {
  String? _url;
  final BareChatBackend _backend = BareChatBackend.screen();
  StreamSubscription<String>? _changes;

  /// Set once the picture was written while the first read was still out.
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    _changes = _backend.onOwnAvatarChanged.listen((url) {
      _changed = true;
      setState(() => _url = url.isEmpty ? null : url);
    });
    _load();
  }

  @override
  void dispose() {
    _changes?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final url = await _backend.getProfileField('avatar_url');
      if (mounted && !_changed && url != null && url.isNotEmpty) {
        setState(() => _url = url);
      }
    } catch (_) {
      // No signed-in account or no avatar set: the letter fallback stays.
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = BCPalette.of(context);
    String? me;
    try {
      me = BareChatBackend().userId;
    } catch (_) {}
    final label = L10n.of(context).settings;
    return withSemanticsIdAndTooltip(
      AppShellIds.railAvatar,
      label,
      Semantics(
        button: true,
        selected: widget.selected,
        label: label,
        child: InkWell(
          key: AppShellKeys.railAvatar,
          onTap: widget.onTap,
          customBorder: const CircleBorder(),
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: widget.selected ? p.acc : p.transparent,
                width: 2,
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: BCAvatar(
                radius: 16,
                avatarUrl: _url,
                name: me?.replaceFirst('@', '') ?? '?',
                resolveMxc: BareChatBackend().resolveMxc,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The phone's bottom tabs.
class ShellTabBar extends StatelessWidget {
  static const double height = 64;

  final ShellTab current;
  final ValueChanged<ShellTab> onSelect;

  const ShellTabBar({super.key, required this.current, required this.onSelect});

  @override
  Widget build(BuildContext context) {
    final p = BCPalette.of(context);
    final w = MediaQuery.sizeOf(context).width / ShellTab.values.length;
    Widget item(ShellTab t, String id, Key k) => _ShellDestination(
      tab: t,
      selected: t == current,
      id: id,
      widgetKey: k,
      onSelect: onSelect,
      width: w,
      height: height,
      captioned: true,
    );
    return Material(
      color: p.sur,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: p.bd)),
        ),
        child: SafeArea(
          top: false,
          child: withContainerSemanticsId(AppShellIds.tabBar, Row(
            key: AppShellKeys.tabBar,
            children: [
              item(ShellTab.chats, AppShellIds.tabChats, AppShellKeys.tabChats),
              item(ShellTab.hub, AppShellIds.tabHub, AppShellKeys.tabHub),
              item(
                ShellTab.directory,
                AppShellIds.tabDirectory,
                AppShellKeys.tabDirectory,
              ),
              item(
                ShellTab.settings,
                AppShellIds.tabSettings,
                AppShellKeys.tabSettings,
              ),
            ],
          )),
        ),
      ),
    );
  }
}
