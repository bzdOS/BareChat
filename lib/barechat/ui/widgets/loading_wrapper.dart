// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_MODULE_LOADING_WRAPPER
/// purpose: Reusable loading + error + empty state wrapper.
/// Replaces ~15 lines of boilerplate (loading ? Center(spinner) : error ? ... : child)
/// in every page with a single widget. Handles the 3 common states:
///   loading → show spinner (or custom loading widget)
///   error   → show error icon + message + retry button
///   empty   → show empty-state CTA (optional)
///   data    → show the child widget
/// END_MODULE_LOADING_WRAPPER

import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:flutter/material.dart';

/// purpose: Wraps a data widget with loading/error/empty states.
/// input:
///   isLoading — show centered spinner (or custom loading widget via loadingBuilder)
///   error — error message string; null = no error
///   isEmpty — show empty-state instead of child
///   emptyWidget — shown when isEmpty (default: icon + "Nothing here")
///   onRetry — callback for the retry button in error state
///   child — the data widget
/// sideEffects: none.
class LoadingWrapper<T extends StatefulWidget> extends StatelessWidget {
  final bool isLoading;
  final String? error;
  final bool isEmpty;
  final Widget? emptyWidget;
  final VoidCallback? onRetry;
  final Widget Function(BuildContext) loadingBuilder;
  final Widget child;

  const LoadingWrapper({
    super.key,
    this.isLoading = false,
    this.error,
    this.isEmpty = false,
    this.emptyWidget,
    this.onRetry,
    this.loadingBuilder = _defaultLoading,
    required this.child,
  });

  static Widget _defaultLoading(BuildContext context) =>
      const Center(child: CircularProgressIndicator());

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    if (isLoading) return loadingBuilder(context);

    if (error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.error_outline,
                size: 48,
                color: theme.colorScheme.error,
              ),
              const SizedBox(height: 12),
              Text(
                error!,
                textAlign: TextAlign.center,
                style: TextStyle(color: theme.colorScheme.error),
              ),
              if (onRetry != null) ...[
                const SizedBox(height: 16),
                FilledButton.tonal(
                  onPressed: onRetry,
                  child: Text((maybeL10n(context)?.retry ?? 'Retry')),
                ),
              ],
            ],
          ),
        ),
      );
    }

    if (isEmpty) {
      return emptyWidget ??
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.inbox_outlined,
                  size: 48,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(height: 12),
                Text(
                  (maybeL10n(context)?.nothingHereLabel ?? 'Nothing here'),
                  style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          );
    }

    return child;
  }
}
