// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart'
    show BCPalette, BCTokens;
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/utils.dart' show formatTimestamp;
import 'package:barechat/barechat/ui/widgets/chat_row_styles.dart';
import 'package:flutter/material.dart';

/// A line of the chat list that is the agent's: drawn like the row of a room
/// (round avatar, the name, the time of the last message, its first words, the
/// tint of the chat open beside the list), so a conversation with the agent
/// sits in the list as a chat and not as a different kind of entry. The
/// sizes are those of the room row.
class AgentChatRow extends StatelessWidget {
  const AgentChatRow({
    super.key,
    required this.title,
    required this.onTap,
    this.preview = '',
    this.updatedAt = 0,
    this.trailing,
    this.icon = Icons.smart_toy_outlined,
    this.glyph,
    this.accent = false,
    this.selected = false,
    this.onLongPress,
  });

  /// The name of the chat.
  final String title;

  /// The first words of the last message; nothing for a row that is not a chat.
  final String preview;

  /// Milliseconds since the epoch of the last message; 0 shows no time.
  final int updatedAt;

  /// A short note on the title's line, after it.
  final Widget? trailing;

  /// The avatar's picture.
  final IconData icon;

  /// An icon of the design, drawn in place of [icon].
  final BCGlyph? glyph;

  /// The avatar in the accent colour: a row that starts something (a new chat).
  final bool accent;

  /// The chat is open in the pane beside the list.
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = BCPalette.of(context);
    final compact = AppState().boolOf(SettingKeys.compactMode);
    return Semantics(
      button: true,
      selected: selected,
      child: Padding(
        padding: chatRowMargin,
        child: Material(
          color: selected ? p.accSoft : p.transparent,
          borderRadius: BorderRadius.circular(BCTokens.radiusRow),
          child: InkWell(
            borderRadius: BorderRadius.circular(BCTokens.radiusRow),
            onTap: onTap,
            onLongPress: onLongPress,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: 8,
                vertical: chatRowVerticalPadding(compact),
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: chatRowAvatarRadius,
                    // the agent and the hub carry the accent, as in the design
                    backgroundColor: accent ? p.acc : p.accSoft,
                    foregroundColor: accent ? p.accInk : p.acc2,
                    child: glyph == null
                        ? Icon(icon, size: 20)
                        : BCIcon(glyph!, size: 20),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: chatRowTitleStyle(),
                              ),
                            ),
                            ?trailing,
                            if (updatedAt > 0)
                              Text(
                                formatTimestamp(
                                  updatedAt,
                                  Localizations.localeOf(context),
                                ),
                                style: chatRowTimeStyle(theme),
                              ),
                          ],
                        ),
                        if (preview.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            preview,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: chatRowPreviewStyle(theme),
                          ),
                        ],
                      ],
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
