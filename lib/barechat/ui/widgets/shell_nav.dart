// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_SHELL_NAV
// purpose: The two navigation surfaces of design system 0.9: the 64 px rail on
//   wide windows and the bottom tab bar on phones.
// intent: Both list the same destinations (chats, discover, settings), read
//   every colour from BCPalette.of(context) so both themes follow the tokens,
//   and carry the AppShellIds semantics identifiers scenarios look controls up by.
// contract: ShellRail and ShellTabBar only report a tap through onSelect; the
//   caller decides whether that navigates. The active destination is marked
//   selected in semantics.
// END_SHELL_NAV
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show AppShellIds, AppShellKeys;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';

enum ShellTab { chats, directory, settings }

extension on ShellTab {
  IconData get icon => switch (this) {
    ShellTab.chats => Icons.chat_bubble_outline,
    ShellTab.directory => Icons.explore_outlined,
    ShellTab.settings => Icons.tune,
  };

  IconData get activeIcon => switch (this) {
    ShellTab.chats => Icons.chat_bubble,
    ShellTab.directory => Icons.explore,
    ShellTab.settings => Icons.tune,
  };

  String label(L10n l10n) => switch (this) {
    ShellTab.chats => l10n.chats,
    ShellTab.directory => l10n.discover,
    ShellTab.settings => l10n.settings,
  };
}

String shellTabLocation(ShellTab tab) => switch (tab) {
  ShellTab.chats => '/bc/rooms',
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

  const _ShellDestination({
    required this.tab,
    required this.selected,
    required this.id,
    required this.widgetKey,
    required this.onSelect,
    required this.width,
    required this.height,
  });

  @override
  Widget build(BuildContext context) {
    final p = BCPalette.of(context);
    final color = selected ? p.acc : p.ink3;
    return withSemanticsId(
      id,
      Semantics(
        button: true,
        selected: selected,
        child: InkWell(
          key: widgetKey,
          onTap: () => onSelect(tab),
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            width: width,
            height: height,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: selected ? p.accSoft : p.transparent,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 3,
                    ),
                    child: Icon(
                      selected ? tab.activeIcon : tab.icon,
                      size: 22,
                      color: color,
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  tab.label(L10n.of(context)),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: color,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The wide-window rail: chats and discover on top, settings at the bottom.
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
      height: 60,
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
                const SizedBox(height: 8),
                if (onNewChat != null) ...[
                  _RailNewChat(onTap: onNewChat!),
                  const SizedBox(height: 8),
                ],
                item(
                  ShellTab.chats,
                  AppShellIds.railChats,
                  AppShellKeys.railChats,
                ),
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
                const SizedBox(height: 8),
                _RailAvatar(
                  selected: current == ShellTab.settings,
                  onTap: () => onSelect(ShellTab.settings),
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
        icon: const Icon(Icons.edit_outlined, size: 22),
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

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final url = await BareChatBackend.screen().getProfileField('avatar_url');
      if (mounted && url != null && url.isNotEmpty) setState(() => _url = url);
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
