// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/features/locale_fallbacks.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show StartupErrorIds, StartupErrorKeys;
import 'package:barechat/barechat/ui/utils.dart' show confirmDialog, withSemanticsId;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

// START_STARTUP_ERROR_APP
// purpose: full-screen start-up failure with Retry and, when [onReset] is given, a confirmed "sign out and reset local data" way out.
// intent: say what actually failed; a store-key failure is not a network failure.
// input: onRetry, onReset (wipes local data; null hides the button), hubUnsent (adds a line to the question when the hub has unsent changes), storeKeyUnavailable (selects the localized key message), storeKeyCause (short platform cause shown under it), error (the failure's own message, shown under the generic title), locale (test override).
// output: widget.
// sideEffects: [onReset] runs only after the user confirms the dialog.
// contract: the cause line is a plain Text (a label in accessibility, so a UIA Name) made selectable by a SelectionArea around the body; never the editable-text widget, which is exposed as a text field whose text is not the Name.
class StartupErrorApp extends StatelessWidget {
  final VoidCallback onRetry;
  final Future<void> Function()? onReset;

  /// Whether the hub holds changes a reset would lose; asked before confirming.
  final Future<bool> Function()? hubUnsent;
  final bool storeKeyUnavailable;
  final String? error;
  final String? storeKeyCause;
  final Locale? locale;
  const StartupErrorApp({
    super.key,
    required this.onRetry,
    this.onReset,
    this.hubUnsent,
    this.storeKeyUnavailable = false,
    this.error,
    this.storeKeyCause,
    this.locale,
  });

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: locale,
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Builder(
        builder: (context) {
          final l10n = L10n.of(context);
          final text = storeKeyUnavailable
              ? l10n.startupStoreKeyUnavailable
              : l10n.startupErrorTitle;
          final detail = storeKeyUnavailable
              ? (storeKeyCause == null || storeKeyCause!.isEmpty ? null : storeKeyCause)
              : (error == null || error!.isEmpty ? null : l10n.startupErrorDetails(error!));
          return Scaffold(
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: SelectionArea(
                 child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    BCIcon(
                      storeKeyUnavailable ? BCIcons.lock : BCIcons.alert,
                      size: 64,
                    ),
                    const SizedBox(height: 16),
                    withSemanticsId(
                      StartupErrorIds.title,
                      Text(text, key: StartupErrorKeys.title, textAlign: TextAlign.center),
                    ),
                    if (detail != null) ...[
                      const SizedBox(height: 12),
                      withSemanticsId(
                        StartupErrorIds.details,
                        Text(detail, key: StartupErrorKeys.details, textAlign: TextAlign.center),
                      ),
                    ],
                    const SizedBox(height: 32),
                    withSemanticsId(
                      StartupErrorIds.retry,
                      ElevatedButton(
                        key: StartupErrorKeys.retry,
                        onPressed: onRetry,
                        child: Text(l10n.retry),
                      ),
                    ),
                    if (onReset != null) ...[
                      const SizedBox(height: 12),
                      withSemanticsId(
                        StartupErrorIds.reset,
                        TextButton(
                          key: StartupErrorKeys.reset,
                          onPressed: () => _confirmAndReset(context),
                          child: Text(l10n.startupResetButton),
                        ),
                      ),
                    ],
                  ],
                 ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

extension on StartupErrorApp {
  /// Asks first; a reset failure is shown instead of swallowed.
  Future<void> _confirmAndReset(BuildContext context) async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final unsent = await hubUnsent?.call() ?? false;
    if (!context.mounted) return;
    final ok = await confirmDialog(
      context,
      title: l10n.startupResetConfirmTitle,
      message: l10n.startupResetConfirmMessage,
      note: unsent
          ? withSemanticsId(
              StartupErrorIds.resetUnsent,
              Text(l10n.startupResetHubUnsent),
            )
          : null,
      confirmLabel: l10n.reset,
      cancelLabel: l10n.cancel,
      destructive: true,
    );
    if (!ok) return;
    try {
      await onReset!();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.startupResetFailed(e.toString()))));
    }
  }
}

// END_STARTUP_ERROR_APP
