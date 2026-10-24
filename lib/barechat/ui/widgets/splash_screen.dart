// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_SPLASH_SCREEN
/// purpose: Branded splash screen shown during app launch.
/// Prevents black screen on desktop (#3312) by rendering immediately
/// while backend init runs in the background.
/// input: message — optional status text (e.g. "Loading rooms...").
/// sideEffects: none.
/// END_SPLASH_SCREEN

import 'package:flutter/material.dart';

class BCSplashScreen extends StatelessWidget {
  final String? message;
  const BCSplashScreen({super.key, this.message});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.chat_bubble, size: 64, color: theme.colorScheme.primary),
            const SizedBox(height: 16),
            Text(
              'BareChat',
              style: theme.textTheme.headlineMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 32),
            const CircularProgressIndicator(),
            if (message != null) ...[
              const SizedBox(height: 16),
              Text(
                message!,
                style: TextStyle(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontSize: 13,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
