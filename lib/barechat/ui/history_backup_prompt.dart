// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_HISTORY_BACKUP_PROMPT
// purpose: Post-login history-backup prompts — ensure a backup after sign-in, tell with a non-blocking notice that a backup was created (its action opens the backup page, which shows the key until the user says it is saved; with no secure storage to keep it, the key is shown at once), offer the restore screen when this device lacks the key, and the lost-key reset path whose new key is shown once in a dialog (Close identified as dialog.recovery-close).
// END_HISTORY_BACKUP_PROMPT

import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/history_backup_capable.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show DialogIds;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

/// The existing recover-backup screen (restore with a recovery key).
const String historyBackupRecoverRoute = '/bc/settings/backup';

/// purpose: after a sign-in, makes sure the account has a history backup so a
/// later device can read earlier encrypted history. When a backup was just
/// created its key is kept in secure storage and a non-blocking snack bar says
/// so, its action opening the backup page; without secure storage the key is
/// shown at once;
/// when a backup exists but this device lacks its secrets a snack bar offers
/// the existing recover-backup screen. Neither leaves the chat list. The key
/// is never put in the notice text or logged. Never throws. [context] must outlive the login screen (use the root
/// navigator's context); [backend] is any backend, only one that is
/// [HistoryBackupCapable] takes part.
Future<void> runHistoryBackupAfterLogin(
  BuildContext context,
  Object backend,
) async {
  if (backend is! HistoryBackupCapable) return;
  try {
    // The account asked about: the user may switch while the core works.
    final facade = BareChatBackend.screen();
    final path = facade.dbPath;
    final result = await backend.ensureHistoryBackup();
    final state = result['state'];
    // Kept before anything else can go wrong: this is the only copy.
    final key = state == 'created'
        ? (result['recovery_key']?.toString() ?? '')
        : '';
    final kept =
        key.isNotEmpty &&
        await facade.keepRecoveryKey(key, path: path);
    // The sign-in navigation is still being applied when the core answers
    // fast; a route pushed before that frame would be swept away with it.
    if (state == 'created' || state == 'needs_recovery_key') {
      await WidgetsBinding.instance.endOfFrame;
    }
    if (state == 'created') {
      if (!context.mounted) return;
      if (key.isNotEmpty && !kept) {
        // No secure storage: show it now or nobody ever sees it.
        await showNewRecoveryKey(context, key);
      } else {
        _showCreatedNotice(context);
      }
    } else if (state == 'needs_recovery_key') {
      if (!context.mounted) return;
      _offerRestore(context);
    } else if (state != 'enabled') {
      debugPrint('history-backup: state $state');
    }
  } catch (e) {
    // The error text could in principle echo secrets: log only the type.
    debugPrint('history-backup: failed (${e.runtimeType})');
  }
}

/// Shows the "backup created, save the recovery key" notice for 30 seconds
/// with an action that opens the backup page, where the kept key can be shown
/// and copied until the user says it is saved. The key is not part of the
/// notice. Does nothing when there is no messenger.
void _showCreatedNotice(BuildContext context) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) {
    debugPrint('history-backup: no ScaffoldMessenger for the created notice');
    return;
  }
  final l10n = L10n.of(context);
  final router = GoRouter.of(context);
  messenger.showSnackBar(
    SnackBar(
      content: Text(l10n.historyBackupCreatedNotice),
      duration: const Duration(seconds: 30),
      persist: false,
      action: SnackBarAction(
        label: l10n.backupShowKeyButton,
        onPressed: () => unawaited(router.push(historyBackupRecoverRoute)),
      ),
    ),
  );
}

/// Shows a recovery key, masked, with reveal and copy. The only way a key is
/// ever put on screen.
Future<void> showNewRecoveryKey(BuildContext context, String key) {
  final l10n = L10n.of(context);
  return showRevealableSecretDialog(
    context,
    title: l10n.backupYourRecoveryKeyTitle,
    secret: key,
    warning: l10n.historyBackupCreatedMessage,
    copiedMessage: l10n.backupRecoveryKeyCopied,
    closeId: DialogIds.recoveryClose,
  );
}

/// Shows the "this device cannot read earlier messages" hint with a Restore
/// action that opens the recover-backup screen. No navigation happens until
/// the user taps the action. Does nothing when there is no messenger.
void _offerRestore(BuildContext context) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) {
    debugPrint('history-backup: no ScaffoldMessenger for the restore hint');
    return;
  }
  final l10n = L10n.of(context);
  final router = GoRouter.of(context);
  messenger.showSnackBar(
    SnackBar(
      content: Text(l10n.historyBackupNeedsKeyMessage),
      duration: const Duration(seconds: 10),
      // A SnackBar with an action persists by default and would never leave
      // the root messenger, covering the composer of whatever chat is open.
      persist: false,
      action: SnackBarAction(
        label: l10n.backupRestoreButton,
        onPressed: () => unawaited(router.push(historyBackupRecoverRoute)),
      ),
    ),
  );
}

/// purpose: "I lost my recovery key" path of the recover-backup screen. After
/// the user confirms that earlier encrypted history held only by the old
/// backup is given up, the core deletes the old server backup and creates a
/// new one; the NEW recovery key is shown once. Returns true when a new key was
/// created and shown. Never logs the key; a failure is shown as a snack bar.
/// [backend] is any backend, only a [HistoryBackupCapable] one takes part.
Future<bool> runLostKeyReset(BuildContext context, Object backend) async {
  final facade = BareChatBackend.screen();
  if (backend is! HistoryBackupCapable) return false;
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final confirmed = await confirmDialog(
    context,
    title: l10n.historyBackupResetTitle,
    message: l10n.historyBackupResetMessage,
    confirmLabel: l10n.reset,
    destructive: true,
  );
  if (!confirmed || !context.mounted) return false;
  try {
    final result = await backend.resetHistoryBackup();
    final key = result['state'] == 'created'
        ? (result['recovery_key']?.toString() ?? '')
        : '';
    if (key.isEmpty) {
      debugPrint(
        'history-backup: reset state ${result['state']} '
        'kind ${result['error_kind']}',
      );
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            l10n.historyBackupResetFailed(
              result['error_kind']?.toString() ?? 'unknown',
            ),
          ),
        ),
      );
      return false;
    }
    await facade.keepRecoveryKey(key);
    if (!context.mounted) return false;
    await showNewRecoveryKey(context, key);
    return true;
  } catch (e) {
    // The error text could in principle echo secrets: log only the type.
    debugPrint('history-backup: reset failed (${e.runtimeType})');
    messenger?.showSnackBar(
      SnackBar(
        content: Text(l10n.historyBackupResetFailed(e.runtimeType.toString())),
      ),
    );
    return false;
  }
}
