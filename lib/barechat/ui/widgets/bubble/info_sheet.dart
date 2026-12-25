// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_INFO_SHEET
/// purpose: The "message info" sheet: send time and read receipts.
// END_BUBBLE_INFO_SHEET
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/widgets/bubble/format.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// REQ-CHAT-013: "Message Info" — sent time plus per-recipient public read
/// receipts, fetched via `BareChatBackend.getReceipts`. Matrix has no
/// separate server-ack "delivered" state distinct from the homeserver simply
/// accepting the event (that moment IS the "Sent" timestamp shown here, no
/// extra round trip needed) — the piece this sheet actually adds over the
/// existing per-message status icon is "who has read it, and when", which
/// nothing else in the app surfaces. Polls while open so a receipt that
/// arrives while the sheet is on screen appears without having to reopen it.
class MessageInfoSheet extends StatefulWidget {
  final String roomId;
  final BCEvent event;
  const MessageInfoSheet({super.key, required this.roomId, required this.event});

  @override
  State<MessageInfoSheet> createState() => _MessageInfoSheetState();
}

class _MessageInfoSheetState extends State<MessageInfoSheet> {
  List<Map<String, dynamic>>? _receipts;
  bool _loading = true;
  Timer? _refreshTimer;
  final BareChatBackend _backend = BareChatBackend.screen();

  @override
  void initState() {
    super.initState();
    _load();
    _refreshTimer = Timer.periodic(const Duration(seconds: 4), (_) => _load());
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final receipts = await _backend.getReceipts(
        widget.roomId,
        widget.event.id,
      );
      if (!mounted) return;
      setState(() {
        _receipts = receipts;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context);
    final l10n = Localizations.of<L10n>(context, L10n);
    final sentTs = DateTime.fromMillisecondsSinceEpoch(
      widget.event.originServerTs,
    ).toLocal();
    final receipts = _receipts ?? const <Map<String, dynamic>>[];
    return SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(BCTokens.space16, BCTokens.space16, BCTokens.space16, BCTokens.space16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n?.messageInfo ?? 'Message Info',
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  BCIcon(BCIcons.send, size: 16, color: theme.colorScheme.primary),
                  const SizedBox(width: 8),
                  Text(
                    l10n?.chatViewMessageInfoSentAt(
                          fullTimestamp(sentTs, locale),
                        ) ??
                        'Sent · ${fullTimestamp(sentTs, locale)}',
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                l10n?.chatViewReadByLabel ?? 'Read by',
                style: theme.textTheme.labelLarge?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 4),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: BCTokens.space8),
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else if (receipts.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: BCTokens.space4),
                  child: Text(
                    l10n?.chatViewNoReadReceiptsLabel ??
                        'No one has read this message yet.',
                    style: TextStyle(
                      fontStyle: FontStyle.italic,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                )
              else
                ...receipts.map((r) {
                  final uid = r['user_id']?.toString() ?? '';
                  final ts = (r['ts'] as num?)?.toInt() ?? 0;
                  final tsLabel = ts > 0
                      ? fullTimestamp(
                          DateTime.fromMillisecondsSinceEpoch(ts).toLocal(),
                          locale,
                        )
                      : 'unknown time';
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: BCTokens.space2),
                    child: Row(
                      children: [
                        BCIcon(
                          BCIcons.checks,
                          size: 14,
                          color: theme.colorScheme.primary,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '${shortSenderId(uid)} · $tsLabel',
                            style: const TextStyle(fontSize: BCTokens.sizeBody),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  );
                }),
              const SizedBox(height: 10),
              Text(
                l10n?.chatViewDeliveredExplanationNote ??
                    'Matrix has no separate "delivered" state beyond the homeserver '
                        'accepting the message (Sent, above) — only public read '
                        'receipts are shown here.',
                style: TextStyle(
                  fontSize: BCTokens.sizeChip,
                  fontStyle: FontStyle.italic,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
