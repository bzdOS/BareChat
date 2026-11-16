// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';

// START_STARTUP_ERROR_APP
// purpose: full-screen start-up failure with a retry button.
// intent: say what actually failed; a store-key failure is not a network failure.
// input: onRetry, storeKeyUnavailable (selects the localized key message), locale (test override).
// output: widget.
// sideEffects: none.
class StartupErrorApp extends StatelessWidget {
  final VoidCallback onRetry;
  final bool storeKeyUnavailable;
  final Locale? locale;
  const StartupErrorApp({
    super.key,
    required this.onRetry,
    this.storeKeyUnavailable = false,
    this.locale,
  });

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: locale,
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Builder(
        builder: (context) {
          final text = storeKeyUnavailable
              ? L10n.of(context).startupStoreKeyUnavailable
              : 'Server unavailable / no network';
          return Scaffold(
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      storeKeyUnavailable ? Icons.lock_outline : Icons.wifi_off,
                      size: 64,
                    ),
                    const SizedBox(height: 16),
                    Text(text, textAlign: TextAlign.center),
                    const SizedBox(height: 32),
                    ElevatedButton(
                      onPressed: onRetry,
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

// END_STARTUP_ERROR_APP
