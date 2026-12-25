// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:math' as math;

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show AgentChatIds, AgentChatKeys;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// One tool call in the agent chat, as the design 0.9 agent steps card shows a
/// step: a mark of the outcome (none recorded: [refused] null), the tool name in monospace, a one-line result, a
/// chevron. Tapping expands the full text in a code block.
class AgentStepRow extends StatefulWidget {
  /// Number of the step in its conversation, from 0.
  final int step;
  final String? objectId;
  final String toolName;
  final String text;
  final bool? refused;
  const AgentStepRow({
    super.key,
    required this.step,
    this.objectId,
    required this.toolName,
    required this.text,
    this.refused,
  });

  @override
  State<AgentStepRow> createState() => _AgentStepRowState();
}

class _AgentStepRowState extends State<AgentStepRow> {
  bool _open = false;

  /// One field of the row, findable by its schema key and identifier.
  Widget _field(Key key, String id, Widget child) =>
      KeyedSubtree(key: key, child: withContainerSemanticsId(id, child));

  @override
  Widget build(BuildContext context) {
    final p = BCPalette.of(context);
    final oneLine = widget.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: p.sur,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(BCTokens.radiusInput),
          side: BorderSide(color: p.bd),
        ),
        clipBehavior: Clip.antiAlias,
        // The expanded text takes taps of its own (selection): a container.
        child: withContainerSemanticsId(
          AgentChatIds.agentToolRow,
          InkWell(
            key: AgentChatKeys.agentToolRow(widget.step),
            onTap: widget.text.isEmpty
                ? null
                : () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      _field(
                        AgentChatKeys.agentToolOutcome(widget.step),
                        AgentChatIds.agentToolOutcome,
                        BCIcon(
                          switch (widget.refused) {
                            true => BCIcons.alert,
                            false => BCIcons.checkCircle,
                            null => BCIcons.history,
                          },
                          size: 14,
                          color: widget.refused == false ? p.acc : p.ink3,
                        ),
                      ),
                      const SizedBox(width: 8),
                      _field(
                        AgentChatKeys.agentToolName(widget.step),
                        AgentChatIds.agentToolName,
                        Text(
                          widget.toolName,
                          style: TextStyle(
                            fontFamily: BCTokens.fontMono,
                            fontSize: BCTokens.sizeMeta,
                            fontWeight: FontWeight.w600,
                            color: p.ink,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      if (widget.objectId case final object?) ...[
                        _field(
                          AgentChatKeys.agentToolObject(widget.step),
                          AgentChatIds.agentToolObject,
                          Text(
                            object,
                            style: TextStyle(
                              fontFamily: BCTokens.fontMono,
                              fontSize: BCTokens.sizeMeta,
                              color: p.ink2,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                      ],
                      if (!_open)
                        Expanded(
                          child: Text(
                            oneLine,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: BCTokens.sizeMeta, color: p.ink2),
                          ),
                        )
                      else
                        const Spacer(),
                      if (widget.text.isNotEmpty)
                        BCIcon(
                          _open ? BCIcons.chevU : BCIcons.chevD,
                          size: 16,
                          color: p.ink3,
                        ),
                    ],
                  ),
                  if (_open) ...[
                    const SizedBox(height: 6),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: p.sur2,
                        borderRadius: BorderRadius.circular(BCTokens.radiusButton),
                      ),
                      child: SelectableText(
                        widget.text,
                        style: TextStyle(
                          fontFamily: BCTokens.fontMono,
                          fontSize: BCTokens.sizeMeta,
                          color: p.ink,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// "The agent is working" pill: three pulsing dots and a caption, as the
/// design shows the typing state. Static dots under reduced motion.
class AgentTypingPill extends StatefulWidget {
  const AgentTypingPill({super.key});

  @override
  State<AgentTypingPill> createState() => _AgentTypingPillState();
}

class _AgentTypingPillState extends State<AgentTypingPill>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );
  bool _reduced = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (_reduced) {
      _c.stop();
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = BCPalette.of(context);
    final l10n = L10n.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      child: Align(
        alignment: Alignment.centerLeft,
        child: withSemanticsId(
          AgentChatIds.agentTyping,
          Row(
            key: AgentChatKeys.agentTyping,
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                decoration: BoxDecoration(
                  color: p.sur,
                  borderRadius: BorderRadius.circular(BCTokens.radiusCard),
                  border: Border.all(color: p.bd),
                ),
                child: AnimatedBuilder(
                  animation: _c,
                  builder: (_, _) => Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < 3; i++)
                        Padding(
                          padding: EdgeInsets.only(right: i < 2 ? 5 : 0),
                          child: Opacity(
                            opacity: _reduced
                                ? 0.6
                                : 0.25 +
                                      0.75 *
                                          (0.5 +
                                              0.5 *
                                                  math.sin((_c.value - i * 0.17) * 2 * math.pi)),
                            child: Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: p.ink3,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Text(
                l10n.agentWorking,
                style: TextStyle(fontSize: BCTokens.sizeMeta, color: p.ink3),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
