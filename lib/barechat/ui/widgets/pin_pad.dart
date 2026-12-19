// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_PIN_PAD
/// purpose: Reusable numeric keypad for PIN entry/setup/lock screens.
/// input: length/maxLength drive the dot indicator; onDigit/onBackspace let
///   the caller own the PIN buffer (a plain String — never parsed to int,
///   so leading/trailing zeros like "00123" round-trip correctly, FC #2388);
///   onSubmit is null to disable the submit button.
/// intent: Every color here comes from Theme.of(context) — no literals — so
///   this widget always matches the app's active theme (dark/light/OLED/
///   accent color) instead of looking like a bespoke, unstyled screen
///   (REQ-THEME-008 / REQ-THEME-009).
/// END_PIN_PAD
import 'package:barechat/barechat/generated/design_tokens.g.dart' show BCPalette;
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:flutter/material.dart';

class PinPad extends StatelessWidget {
  final int length;
  final int maxLength;
  final ValueChanged<String> onDigit;
  final VoidCallback onBackspace;
  final VoidCallback? onSubmit;
  final String submitLabel;

  const PinPad({
    required this.length,
    required this.onDigit,
    required this.onBackspace,
    this.maxLength = 8,
    this.onSubmit,
    this.submitLabel = 'Unlock',
    super.key,
  });

  static const _rows = [
    ['1', '2', '3'],
    ['4', '5', '6'],
    ['7', '8', '9'],
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = BCPalette.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var i = 0; i < maxLength; i++)
              Container(
                width: 12,
                height: 12,
                margin: const EdgeInsets.symmetric(horizontal: 5),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: i < length
                      ? theme.colorScheme.primary
                      : p.transparent,
                  border: Border.all(
                    color: theme.colorScheme.outline,
                    width: 1.5,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 28),
        for (final row in _rows)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [for (final d in row) _key(context, d)],
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const SizedBox(width: 72, height: 72),
              _key(context, '0'),
              SizedBox(
                width: 72,
                height: 72,
                child: IconButton(
                  onPressed: length > 0 ? onBackspace : null,
                  icon: const Icon(Icons.backspace_outlined),
                  tooltip: (maybeL10n(context)?.pinPadDeleteDigit ?? 'Delete digit'),
                ),
              ),
            ],
          ),
        ),
        if (onSubmit != null) ...[
          const SizedBox(height: 12),
          SizedBox(
            width: 200,
            child: FilledButton(onPressed: onSubmit, child: Text(submitLabel)),
          ),
        ],
      ],
    );
  }

  Widget _key(BuildContext context, String digit) {
    final theme = Theme.of(context);
    final enabled = length < maxLength;
    return SizedBox(
      width: 72,
      height: 72,
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Material(
          color: theme.colorScheme.surfaceContainerHighest,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: enabled ? () => onDigit(digit) : null,
            child: Center(
              child: Text(
                digit,
                style: theme.textTheme.headlineSmall?.copyWith(
                  color: theme.colorScheme.onSurface,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
