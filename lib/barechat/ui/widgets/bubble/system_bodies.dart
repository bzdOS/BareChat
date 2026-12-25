// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_SYSTEM_BODIES
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'dart:convert';

import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/widgets/bubble/body_style.dart';
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

extension BubbleSystemBodies on BCMessageBubbleInputs {
  Widget unsupportedBody(ThemeData theme, BuildContext context) {
    final color = theme.colorScheme.onSurfaceVariant;
    // Deferred-loading-safe lookup — see build()'s own comment on why this
    // uses the nullable `Localizations.of<L10n>` rather than
    // `L10n.of(context)`: this method is reached from build() itself
    // (row 800-ish, `unsupportedBody(theme, context)`), so it can run on
    // the very first frame before the locale delegate has resolved.
    final l10n = Localizations.of<L10n>(context, L10n);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // The visible Text right below already states this, so no Tooltip
        // on top of it (would just repeat the same words).
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            BCIcon(BCIcons.help, size: 16, color: color),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                l10n?.chatViewUnsupportedMessageType ??
                    'Unsupported message type',
                style: TextStyle(
                  fontSize: fontSize,
                  fontStyle: FontStyle.italic,
                  color: color,
                ),
              ),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(top: BCTokens.space2),
          child: Text(
            l10n?.chatViewUnsupportedMessageTypeDescription ??
                'This message type is not supported yet.',
            style: TextStyle(
              fontSize: BCTokens.sizeMeta,
              fontStyle: FontStyle.italic,
              color: color,
            ),
          ),
        ),
        // REQ-THEME-019: was a bare GestureDetector — reachable by mouse/
        // touch only, invisible to keyboard focus traversal. Material +
        // InkWell is focusable and Enter/Space-activatable by default; the
        // visible Text is excluded from semantics so it doesn't duplicate
        // into this Semantics node's label (same pattern as
        // image_filter_editor.dart's filter chips).
        Semantics(
          button: true,
          label: l10n?.chatViewViewSourceAction ?? 'View source',
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: () => showSourceDialog(context),
              child: ExcludeSemantics(
                child: Text(
                  l10n?.chatViewViewSourceAction ?? 'View source',
                  style: TextStyle(
                    fontSize: BCTokens.sizeMeta,
                    decoration: TextDecoration.underline,
                    color: color,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Security-visibility placeholder for encrypted messages that could not be
  /// decrypted (REQ-E2EE, e2ee-keys). Distinct from unsupportedBody: a
  /// lock icon + red-tinted text signals "keys problem" rather than "feature
  /// gap", and the description names the specific failure. The raw ciphertext
  /// is still reachable via 'View source'.
  Widget decryptFailureBody(ThemeData theme, BuildContext context) {
    final color = outgoing
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.error;
    final l10n = Localizations.of<L10n>(context, L10n);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            BCIcon(BCIcons.lock, size: 14, color: color),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                l10n?.chatViewUnableToDecrypt ?? 'Unable to decrypt',
                style: TextStyle(
                  fontSize: fontSize,
                  fontStyle: FontStyle.italic,
                  color: color,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(top: BCTokens.space2),
          child: Text(
            event.utdReason == 'waiting'
                ? (l10n?.chatViewUnableToDecryptWaitingDescription ??
                      'Waiting for the encryption key for this message. It may still arrive.')
                : (l10n?.chatViewUnableToDecryptDescription ??
                      'The encryption key for this message is not available on this device.'),
            style: TextStyle(
              fontSize: BCTokens.sizeMeta,
              fontStyle: FontStyle.italic,
              color: color,
            ),
          ),
        ),
        Semantics(
          button: true,
          label: l10n?.chatViewViewSourceAction ?? 'View source',
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: () => showSourceDialog(context),
              child: ExcludeSemantics(
                child: Text(
                  l10n?.chatViewViewSourceAction ?? 'View source',
                  style: TextStyle(
                    fontSize: BCTokens.sizeMeta,
                    decoration: TextDecoration.underline,
                    color: color,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Muted italic "Message removed" placeholder with a delete icon.
  /// Wrapped in a Tooltip explaining that the message was removed.
  Widget redactedBody(ThemeData theme, L10n? l10n) {
    final color = outgoing
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onSurfaceVariant;
    final reason = event.content?['reason'];
    final reasonText = reason is String && reason.trim().isNotEmpty
        ? reason.trim()
        : null;
    final message = reasonText != null
        ? (l10n?.chatViewRemovedWithReasonTooltip(reasonText) ??
              'This message was removed: $reasonText')
        : (l10n?.chatViewRemovedTooltip ?? 'This message was removed.');
    return Tooltip(
      message: message,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          BCIcon(BCIcons.trash, size: 16, color: color),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              l10n?.chatViewMessageRemovedLabel ?? 'Message removed',
              style: TextStyle(
                fontSize: fontSize,
                fontStyle: FontStyle.italic,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Show the raw event JSON (full body included) so the content of an
  /// unsupported message stays inspectable ('View source').
  void showSourceDialog(BuildContext context) {
    final l10n = Localizations.of<L10n>(context, L10n);
    final json = jsonEncode({
      'event_id': event.id,
      'sender': event.senderId,
      'type': event.eventType ?? event.messageType,
      'content': event.content ?? {},
      'origin_server_ts': event.originServerTs,
      'body': event.body,
    });
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Tooltip(
              message: l10n?.chatViewRawEventJsonTooltip ?? 'Raw event JSON',
              child: BCIcon(BCIcons.code, size: 20),
            ),
            SizedBox(width: 8),
            Text(l10n?.chatViewEventSourceLabel ?? 'Event source'),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText(
                'event_id: ${event.id}',
                style: const TextStyle(
                  fontFamily: BCTokens.fontMono,
                  fontSize: BCTokens.sizeMeta,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              SelectableText(
                json,
                style: const TextStyle(fontFamily: BCTokens.fontMono, fontSize: BCTokens.sizeMeta),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l10n?.close ?? 'Close'),
          ),
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: json));
              Navigator.pop(ctx);
            },
            child: Text(l10n?.copy ?? 'Copy'),
          ),
        ],
      ),
    );
  }
}
