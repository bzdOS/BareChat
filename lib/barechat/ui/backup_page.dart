// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BACKUP_PAGE
/// purpose: Chat backup (SSSS) management — status, enable, recovery key.
// END_BACKUP_PAGE
import 'dart:async';
import 'package:barechat/barechat/ui/widgets/bc_hover_tip.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show BackupIds, BackupKeys, DialogIds;
import 'package:barechat/barechat/ui/history_backup_prompt.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/dialogs.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class BCBackupPage extends StatefulWidget {
  const BCBackupPage({super.key});
  @override
  State<BCBackupPage> createState() => _BCBackupPageState();
}

class _BCBackupPageState extends State<BCBackupPage>
    with ErrorHandler<BCBackupPage> {
  static const _autoRefreshInterval = Duration(seconds: 30);

  final _backend = BareChatBackend();
  Map<String, dynamic>? _status;
  DateTime? _lastUpdated;
  bool _loading = true;
  bool _busy = false;
  bool _hybridV2 = false;
  bool _keyTested = false;
  Timer? _autoRefresh;
  DateTime? _backupEnabledSince;

  /// The key still to be saved by the user; null once confirmed (or never
  /// held here).
  String? _unsavedKey;

  /// REQ-E2EE-*: set when the last [BareChatBackend.backupState] call threw.
  /// Backup status is a security-relevant fact (is my message history
  /// actually recoverable?) — a failed fetch must not be allowed to read as
  /// "backup is off", which is what happened before this field existed: on
  /// failure `_status` stayed null, and null-safe reads of `_status?['enabled']`
  /// fall back to false/red-icon "off" just like a real, confirmed-off backup.
  String? _statusLoadError;

  /// True only when we have never successfully learned the real status —
  /// the on/off summary below must show this as its own third state, not
  /// silently collapse into "off".
  bool get _statusUnknown => _status == null && _statusLoadError != null;

  /// The account has a key backup on the server that is not active on this
  /// device (the key is missing here). Enabling backup would collide with, or
  /// replace, that backup: the only sensible step is entering the recovery key.
  bool get _serverBackupNotHere =>
      _status?['enabled'] != true && _status?['exists_on_server'] == true;

  /// REQ-MISC-013: restore-on-a-new-device controls.
  final _restoreKeyController = TextEditingController();
  bool _restoring = false;
  String? _restoreResult;
  // Tracked separately from _restoreResult's display text so the
  // success/failure color below doesn't depend on matching an English
  // string prefix — that would break once _restoreResult's text is a
  // localized (non-English) string.
  bool _restoreSucceeded = false;

  @override
  void initState() {
    super.initState();
    _load();
    _autoRefresh = Timer.periodic(_autoRefreshInterval, (_) => _load());
  }

  @override
  void dispose() {
    _autoRefresh?.cancel();
    _restoreKeyController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      _status = await _backend.backupState();
      _statusLoadError = null;
      // Only stamp "last updated" on an actual successful fetch — stamping
      // it unconditionally (as before) would tell the user their stale or
      // missing status was just confirmed, when it was never checked.
      _lastUpdated = DateTime.now();
    } catch (e) {
      _statusLoadError = e.toString();
    }
    if (_status?['enabled'] == true && _backupEnabledSince == null) {
      _backupEnabledSince = DateTime.now();
    }
    if (mounted) setState(() => _loading = false);
    // The page does not wait for the keyring: it may be asking to be unlocked.
    final unsaved = await _backend.unsavedRecoveryKey();
    if (mounted) setState(() => _unsavedKey = unsaved);
  }

  Future<void> _refresh() async {
    final l10n = L10n.of(context);
    setState(() => _keyTested = false);
    await _load();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          _statusLoadError == null
              ? l10n.backupStatusRefreshed
              : l10n.backupStatusRefreshFailedMessage(_statusLoadError!),
        ),
      ),
    );
  }

  /// The kept key, unless another device has replaced it since: a key that no
  /// longer opens the storage is dropped instead of being offered for saving.
  /// An answer that could not be got leaves it on offer.
  Future<String?> _keptKey() async {
    final l10n = L10n.of(context);
    final key = await _backend.unsavedRecoveryKey();
    if (key == null) return null;
    try {
      if ((await _backend.checkRecoveryKey(key))['state'] != 'wrong_key') {
        return key;
      }
    } catch (e) {
      debugPrint('recovery-key: not checked (${e.runtimeType})');
      return key;
    }
    await _backend.forgetRecoveryKey();
    if (!mounted) return null;
    setState(() => _unsavedKey = null);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(l10n.backupKeyReplacedElsewhere)));
    return null;
  }

  Future<void> _showKeptKey() async {
    final key = await _keptKey();
    if (key != null && mounted) await showNewRecoveryKey(context, key);
  }

  Future<void> _copyKeptKey() async {
    final l10n = L10n.of(context);
    final key = await _keptKey();
    if (key == null) return;
    await Clipboard.setData(ClipboardData(text: key));
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(l10n.backupRecoveryKeyCopied)));
  }

  /// "I have saved the key": only then does the app drop its copy.
  Future<void> _confirmKeySaved() async {
    final l10n = L10n.of(context);
    final ok = await confirmDialog(
      context,
      title: l10n.backupKeySavedButton,
      message: l10n.backupKeySavedMessage,
      confirmLabel: l10n.backupKeySavedButton,
    );
    if (!ok || !mounted) return;
    final removed = await _backend.forgetRecoveryKey();
    if (!mounted) return;
    if (removed) {
      setState(() => _unsavedKey = null);
    } else {
      showError(Exception(l10n.backupKeyNotRemoved));
    }
  }

  /// "Check my key": the user types the key they saved; the core only says
  /// whether it opens the secret storage.
  Future<void> _checkRecoveryKey() async {
    final l10n = L10n.of(context);
    final key = await showDialog<String>(
      context: context,
      builder: (_) => const _CheckKeyDialog(),
    );
    if (key == null || key.trim().isEmpty || !mounted) return;
    try {
      final result = await _backend.checkRecoveryKey(key.trim());
      if (!mounted) return;
      final state = result['state'];
      setState(() => _keyTested = state == 'valid');
      final answer = switch (state) {
        'valid' => l10n.backupCheckKeyValid,
        'wrong_key' => l10n.backupCheckKeyWrong,
        'no_storage' => l10n.backupCheckKeyNoStorage,
        _ => l10n.backupCheckKeyFailed(
          result['error']?.toString() ?? 'unknown',
        ),
      };
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: withSemanticsId(
            BackupIds.backupCheckResult,
            Text(answer, key: BackupKeys.backupCheckResult),
          ),
        ),
      );
    } catch (e) {
      if (mounted) showError(e);
    }
  }

  /// "Create a new key": only after the warning that the old one stops
  /// working; the new key is shown right away, once.
  Future<void> _createNewKey() async {
    final l10n = L10n.of(context);
    final ok = await confirmDialog(
      context,
      title: l10n.backupNewKeyTitle,
      message: l10n.backupResetKeyMessage,
      confirmLabel: l10n.backupNewKeyButton,
      destructive: true,
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    try {
      final result = await _backend.newRecoveryKey();
      if (!mounted) return;
      final key = result['state'] == 'created'
          ? (result['recovery_key']?.toString() ?? '')
          : '';
      setState(() {
        _busy = false;
        _keyTested = false;
      });
      if (key.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              result['state'] == 'needs_recovery_key'
                  ? l10n.backupNewKeyNeedsKey
                  : l10n.backupNewKeyFailed(
                      result['error']?.toString() ?? 'unknown',
                    ),
            ),
          ),
        );
        return;
      }
      await _backend.keepRecoveryKey(key);
      if (!mounted) return;
      await showNewRecoveryKey(context, key);
      await _load();
    } catch (e) {
      if (mounted) showError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showBackupHelp() async {
    final l10n = L10n.of(context);
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.backupHowItWorksTitle),
        content: Text(l10n.backupHowItWorksExplanation),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.ok),
          ),
        ],
      ),
    );
  }

  // START_BACKUP_ENABLE_ALGORITHM
  /// purpose: Enable key backup with the algorithm the user chose: `v1` (the
  ///   current algorithm) or `v2` (hybrid), per [_hybridV2]. The choice
  ///   reaches the core through [BareChatBackend.enableBackup] so
  ///   `backup_state` reports the matching `"version"`.
  /// input: none (reads [_hybridV2]).
  /// output: shows a snackbar on failure via [tryOrSnack]; reloads status.
  // END_BACKUP_ENABLE_ALGORITHM
  Future<void> _enable() async {
    final l10n = L10n.of(context);
    setState(() => _busy = true);
    try {
      await tryOrSnack(() async {
        await _backend.enableBackup(_hybridV2 ? 'v2' : 'v1');
        await _load();
      }, label: l10n.backupEnableLabel);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// REQ-AUTH-026: run [MatrixBackend.bootstrapCrossSigning], and if the
  /// homeserver requires User-Interactive Auth, prompt for the account
  /// password and retry with it — instead of failing outright on any
  /// homeserver that requires UIA for this operation.
  Future<bool> _bootstrapWithUiaPrompt() async {
    final l10n = L10n.of(context);
    try {
      await _backend.bootstrapCrossSigning();
      return true;
    } on UiaRequiredException {
      if (!mounted) return false;
      final password = await showDialog<String>(
        context: context,
        builder: (ctx) => BCInputDialog(
          title: l10n.devicesConfirmPasswordTitle,
          label: l10n.password,
          hint: l10n.devicesUiaHintCrossSigning,
          obscureText: true,
        ),
      );
      if (password == null || password.isEmpty) return false;
      try {
        await _backend.bootstrapCrossSigningWithPassword(password);
        return true;
      } catch (e) {
        if (mounted)
          showError(e, label: l10n.devicesCrossSigningSetupFailedLabel);
        return false;
      }
    } catch (e) {
      if (mounted)
        showError(e, label: l10n.devicesCrossSigningSetupFailedLabel);
      return false;
    }
  }

  Future<void> _bootstrapCrossSigning() async {
    setState(() => _busy = true);
    try {
      if (await _bootstrapWithUiaPrompt()) await _load();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Recovery key lost: replace the account's key backup (see
  /// [runLostKeyReset]); the new key is shown once.
  Future<void> _resetLostBackup() async {
    if (await runLostKeyReset(context, _backend.backend) && mounted) {
      await _load();
    }
  }

  /// REQ-MISC-013: restore encrypted room history on this device using a
  /// recovery key generated on a previous device.
  Future<void> _restoreBackup() async {
    final l10n = L10n.of(context);
    final key = _restoreKeyController.text.trim();
    if (key.isEmpty) return;
    setState(() {
      _restoring = true;
      _restoreResult = null;
      _restoreSucceeded = false;
    });
    try {
      await _backend.recoverBackup(key);
      if (!mounted) return;
      setState(() {
        _restoreResult = l10n.backupRestoredMessage;
        _restoreSucceeded = true;
      });
      _restoreKeyController.clear();
      await _load();
    } catch (e) {
      if (mounted) {
        setState(() {
          _restoreResult = l10n.backupRestoreFailedMessage(friendlyError(e, l10n));
          _restoreSucceeded = false;
        });
      }
    } finally {
      if (mounted) setState(() => _restoring = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Semantics(
          header: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Tooltip(
                message: l10n.backupKeyBackupSettingsTooltip,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.cloud),
                    const SizedBox(width: 8),
                    Text(l10n.chatBackup),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(left: 32),
                child: BCHoverTip(
                  semanticsTooltip: true,
                  message: l10n.backupUnlocksHistoryTooltip,
                  child: Text(
                    l10n.backupProtectsHistorySubtitle,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          IconButton(
            tooltip: l10n.backupKeyBackupTooltip,
            icon: const Icon(Icons.backup_outlined),
            onPressed: _showBackupHelp,
          ),
          IconButton(
            onPressed: _refresh,
            icon: const Icon(Icons.refresh),
            tooltip: l10n.backupRefreshStatusTooltip,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                // REQ-E2EE-*: a failed status fetch must read as "unknown",
                // never as the confirmed-off state the icon/label below would
                // otherwise show by default (see _statusLoadError's doc).
                if (_status == null && _statusLoadError != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Card(
                      color: theme.colorScheme.errorContainer,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          children: [
                            Icon(
                              Icons.error_outline,
                              color: theme.colorScheme.onErrorContainer,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                l10n.backupStatusUnknownNote,
                                style: TextStyle(
                                  color: theme.colorScheme.onErrorContainer,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    l10n.backupKeepsRecoverableNote,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    l10n.backupKeepsHistorySafeNote,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    l10n.backupStoredOnHomeserverNote,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l10n.backupEncryptionKeysNote,
                            style: TextStyle(
                              fontSize: 12,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          if (!_serverBackupNotHere)
                            Text(
                              l10n.backupStateLabel(
                                _status?['state']?.toString() ?? 'unknown',
                              ),
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          Text(
                            l10n.backupRestoreFromAnotherDeviceNote,
                            style: TextStyle(
                              fontSize: 12,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          Text(
                            l10n.backupKeysRestoreHistoryNote,
                            style: TextStyle(
                              fontSize: 12,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          Text(
                            l10n.backupRecoveryKeyRestoresHistoryNote,
                            style: TextStyle(
                              fontSize: 12,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    withHoverTooltip(
                      l10n.backupHowItWorksTitle,
                      IconButton(
                        tooltip: l10n.backupHowItWorksTitle,
                        icon: Icon(
                          Icons.help_outline,
                          size: 20,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        onPressed: _showBackupHelp,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                BCHoverTip(
                  semanticsTooltip: true,
                  message: l10n.backupStatusRecoveryTooltip,
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.backup,
                                size: 48,
                                color: theme.colorScheme.primary,
                              ),
                              const SizedBox(width: 8),
                              withTooltipBoundary(Tooltip(
                                message: _statusUnknown
                                    ? l10n.backupStatusUnknownLabel
                                    : (_status?['enabled'] == true
                                          ? l10n.backupActiveTooltip
                                          : (_serverBackupNotHere
                                                ? l10n.backupOnServerOnlyLabel
                                                : l10n.backupIsOffLabel)),
                                child: Icon(
                                  _statusUnknown
                                      ? Icons.help_outline
                                      : (_status?['enabled'] == true
                                            ? Icons.verified_user
                                            : Icons.backup_outlined),
                                  size: 32,
                                  color: _statusUnknown
                                      ? theme.colorScheme.onSurfaceVariant
                                      : (_status?['enabled'] == true
                                            ? BCPalette.of(context).acc
                                            : theme.colorScheme.error),
                                ),
                              )),
                              if (_status?['enabled'] == true) ...[
                                const SizedBox(width: 8),
                                Icon(
                                  Icons.cloud_done,
                                  size: 32,
                                  color: theme.colorScheme.primary,
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(
                                  color: _statusUnknown
                                      ? theme.colorScheme.onSurfaceVariant
                                      : (_status?['enabled'] == true
                                            ? BCPalette.of(context).acc
                                            : theme
                                                  .colorScheme
                                                  .onSurfaceVariant),
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: BCHoverTip(
                                  semanticsTooltip: true,
                                  message: l10n.backupStatusTooltip,
                                  child: Text(
                                    _statusUnknown
                                        ? l10n.backupStatusUnknownLabel
                                        : (_status?['enabled'] == true
                                              ? l10n.backupIsOnLabel
                                              : (_serverBackupNotHere
                                                    ? l10n.backupOnServerOnlyLabel
                                                    : l10n.backupIsOffLabel)),
                                    style: theme.textTheme.titleMedium
                                        ?.copyWith(
                                          color: _statusUnknown
                                              ? theme
                                                    .colorScheme
                                                    .onSurfaceVariant
                                              : (_status?['enabled'] == true
                                                    ? BCPalette.of(context).acc
                                                    : theme.colorScheme.error),
                                          fontWeight: FontWeight.bold,
                                        ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              if (!_statusUnknown && !_serverBackupNotHere)
                                Tooltip(
                                  message: l10n.backupCurrentStatusTooltip,
                                  child: Chip(
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 4,
                                    ),
                                    label: Text(
                                      _status?['enabled'] == true
                                          ? l10n.backupOnChip
                                          : l10n.backupOffChip,
                                      style: const TextStyle(fontSize: 11),
                                    ),
                                    backgroundColor: _status?['enabled'] == true
                                        ? BCPalette.of(context).acc.withValues(alpha: 0.12)
                                        : theme.colorScheme.onSurfaceVariant
                                              .withValues(alpha: 0.12),
                                    side: BorderSide.none,
                                    avatar: _status?['enabled'] == true
                                        ? Icon(
                                            Icons.check_circle,
                                            size: 14,
                                            color: BCPalette.of(context).acc,
                                          )
                                        : Icon(
                                            Icons.pause_circle_outline,
                                            size: 14,
                                            color: theme
                                                .colorScheme
                                                .onSurfaceVariant,
                                          ),
                                  ),
                                ),
                            ],
                          ),
                          if (_status?['enabled'] == true) ...[
                            const SizedBox(height: 4),
                            Text(
                              l10n.backupUploadsContinuouslyNote,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            Text(
                              l10n.backupRestoreAnyDeviceNote,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            Text(
                              l10n.backupStoredEncryptedNote,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            Text(
                              l10n.backupKeysEncryptedUploadNote,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            Text(
                              l10n.backupEncryptedBeforeUploadNote,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            Text(
                              l10n.backupHomeserverCantReadNote,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            Text(
                              l10n.backupKeyNeverLeavesDeviceNote,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            Text(
                              l10n.backupAppliesThisAccountNote,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            Text(
                              l10n.backupNewMessagesAutoNote,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            Text(
                              l10n.backupDeletingAccountErasesNote,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                          if (_serverBackupNotHere) ...[
                            const SizedBox(height: 8),
                            Text(
                              l10n.backupOnServerEnterKeyNote,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ] else if (_status?['enabled'] != true) ...[
                            const SizedBox(height: 8),
                            Text(
                              l10n.backupNotRecoverableUntilEnabledNote,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                          if (!_serverBackupNotHere)
                            BCHoverTip(
                              semanticsTooltip: true,
                              message: l10n.backupCurrentStateTooltip,
                              child: Text(
                                l10n.backupStateValueLabel(
                                  _status?['state']?.toString() ?? 'unknown',
                                ),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          const SizedBox(height: 2),
                          Text(
                            l10n.backupMayTakeMinutesNote,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 12,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          if (_status?['version'] != null ||
                              _status?['key_backup_version'] != null) ...[
                            Tooltip(
                              message: l10n.backupVersionTooltip,
                              child: Text(
                                l10n.backupVersionLabel(
                                  (_status?['version'] ??
                                          _status?['key_backup_version'])
                                      .toString(),
                                ),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                          if (_status?['enabled'] == true &&
                              _backupEnabledSince != null)
                            Tooltip(
                              message: l10n.backupEnabledSinceTooltip,
                              child: Text(
                                l10n.backupEnabledSinceLabel(
                                  '${_backupEnabledSince!.hour.toString().padLeft(2, '0')}:${_backupEnabledSince!.minute.toString().padLeft(2, '0')}',
                                ),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          if (_status?['enabled'] == true)
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.verified_user,
                                    size: 16,
                                    color: theme.colorScheme.primary,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    l10n.backupCrossSigningReadyLabel,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          if (_lastUpdated != null) ...[
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Text(
                                l10n.backupUpdatedLabel(
                                  '${_lastUpdated!.hour.toString().padLeft(2, '0')}:${_lastUpdated!.minute.toString().padLeft(2, '0')}',
                                ),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                l10n.backupAutoRefreshLabel(
                                  _autoRefreshInterval.inSeconds,
                                ),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                // REQ-MISC-013: real restore-on-a-new-device flow. Always
                // shown (not gated on this device's own backup state) — the
                // whole point is restoring on a device that has nothing
                // backed up yet.
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.cloud_download_outlined,
                              color: theme.colorScheme.primary,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              l10n.backupRestoreOnDeviceTitle,
                              style: theme.textTheme.titleSmall,
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          l10n.backupRestoreOnDeviceDescription,
                          style: TextStyle(
                            fontSize: 12,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _restoreKeyController,
                          enabled: !_restoring,
                          minLines: 1,
                          maxLines: 3,
                          decoration: InputDecoration(
                            labelText: l10n.backupRecoveryKeyFieldLabel,
                            hintText: 'EsTx A5CH gxeN …',
                            border: const OutlineInputBorder(),
                          ),
                          onSubmitted: (_) => _restoreBackup(),
                        ),
                        const SizedBox(height: 8),
                        Align(
                          alignment: Alignment.centerRight,
                          child: _restoring
                              ? const Padding(
                                  padding: EdgeInsets.symmetric(vertical: 8),
                                  child: SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  ),
                                )
                              : FilledButton.icon(
                                  onPressed: _restoreBackup,
                                  icon: const Icon(Icons.lock_open),
                                  label: Text(l10n.backupRestoreButton),
                                ),
                        ),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed: _restoring ? null : _resetLostBackup,
                            child: Text(l10n.historyBackupResetButton),
                          ),
                        ),
                        if (_restoreResult != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            _restoreResult!,
                            style: TextStyle(
                              fontSize: 12,
                              color: _restoreSucceeded
                                  ? BCPalette.of(context).acc
                                  : theme.colorScheme.error,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: withTooltipBoundary(Tooltip(
                    message: l10n.backupStatusUpdatesTooltip,
                    child: Text(
                      l10n.backupStatusRefreshesAutoNote,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  )),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: withTooltipBoundary(Tooltip(
                    message: l10n.backupContinuesInAppTooltip,
                    child: Text(
                      l10n.backupRunsBackgroundNote,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  )),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: withTooltipBoundary(Tooltip(
                    message: l10n.backupResumesReconnectTooltip,
                    child: Text(
                      l10n.backupResumesReconnectTooltip,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  )),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    l10n.backupSyncsOnlineNote,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    l10n.backupRunsQuietlyNote,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                if (_status?['enabled'] == true) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primaryContainer.withValues(
                        alpha: 0.45,
                      ),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.key,
                          size: 18,
                          color: theme.colorScheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            l10n.backupSafetyNetNote,
                            style: TextStyle(
                              fontSize: 13,
                              color: theme.colorScheme.onPrimaryContainer,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (_status?['enabled'] == true &&
                    (_status?['state'] as String? ?? '').isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Tooltip(
                    message: l10n.backupStateTooltip,
                    child: Text(
                      l10n.backupStateLabel2(
                        _status?['state']?.toString() ?? '',
                      ),
                      style: TextStyle(
                        fontSize: 12,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
                if (_busy) ...[
                  const SizedBox(height: 12),
                  const LinearProgressIndicator(),
                ],
                const SizedBox(height: 12),
                Text(
                  l10n.backupEncryptsKeysNote,
                  style: TextStyle(
                    fontSize: 12,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                if (_status?['enabled'] == true)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l10n.backupReadinessChecklistTitle,
                            style: theme.textTheme.titleSmall,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            l10n.backupEverythingGreenNote,
                            style: TextStyle(
                              fontSize: 12,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Icon(
                                Icons.check_circle,
                                size: 18,
                                color: BCPalette.of(context).acc,
                              ),
                              const SizedBox(width: 8),
                              Expanded(child: Text(l10n.backupReadyLabel)),
                            ],
                          ),
                          if (_keyTested) ...[
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Icon(
                                  Icons.check_circle,
                                  size: 18,
                                  color: BCPalette.of(context).acc,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    l10n.backupKeyVerifiedJustNowLabel,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                if (_status?['enabled'] == true) ...[
                  const SizedBox(height: 8),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l10n.backupIncludesTitle,
                            style: theme.textTheme.titleSmall,
                          ),
                          const SizedBox(height: 8),
                          for (final item in [
                            l10n.backupItemEncryptedKeys,
                            l10n.backupItemDeviceVerificationKeys,
                            l10n.backupItemRestorable,
                          ]) ...[
                            Row(
                              children: [
                                Icon(
                                  Icons.check_circle,
                                  size: 18,
                                  color: BCPalette.of(context).acc,
                                ),
                                const SizedBox(width: 8),
                                Expanded(child: Text(item)),
                              ],
                            ),
                            const SizedBox(height: 8),
                          ],
                          Text(
                            l10n.backupOnlyKeysBackedUpNote,
                            style: TextStyle(
                              fontSize: 12,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                if (_status?['enabled'] != true && !_serverBackupNotHere) ...[
                  Text(
                    l10n.backupEncryptsKeysNote,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  // contract: v2 is opt-in. Selecting it reveals the
                  // incompatibility warning and marks the enable action as
                  // BareChat-only. Every control carries its schema id so a
                  // scenario finds it by id, never by caption.
                  // START_BACKUP_HYBRID_V2_CHOICE
                  withSemanticsId(
                    BackupIds.backupHybridToggle,
                    SwitchListTile(
                      key: BackupKeys.backupHybridToggle,
                      value: _hybridV2,
                      onChanged: _busy
                          ? null
                          : (value) =>
                              setState(() => _hybridV2 = value ?? false),
                      title: Text(l10n.backupHybridToggleLabel),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                  if (_hybridV2) ...[
                    const SizedBox(height: 8),
                    withSemanticsId(
                      BackupIds.backupHybridWarning,
                      Container(
                        key: BackupKeys.backupHybridWarning,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.errorContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.warning_amber_rounded,
                              color: theme.colorScheme.onErrorContainer,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                l10n.backupHybridV2Warning,
                                style: TextStyle(
                                  color: theme.colorScheme.onErrorContainer,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  // END_BACKUP_HYBRID_V2_CHOICE
                  if (_busy)
                    const Center(
                      child: Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(strokeWidth: 3),
                        ),
                      ),
                    )
                  else
                    withSemanticsIdAndTooltip(
                      BackupIds.backupEnable,
                      l10n.backupTurnOnTooltip,
                      FilledButton.icon(
                        key: BackupKeys.backupEnable,
                        onPressed: _enable,
                        icon: const Icon(Icons.lock),
                        label: Text(
                          _hybridV2
                              ? l10n.backupHybridToggleLabel
                              : l10n.backupEnableButton,
                        ),
                      ),
                    ),
                  const SizedBox(height: 8),
                  Text(
                    l10n.backupStartsImmediatelyNote,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    l10n.backupStoresKeysSafelyNote,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    l10n.backupReEnableAnytimeNote,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    l10n.backupLostKeyNote,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    l10n.backupRestoreFromSignInNote,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    l10n.backupRestoringHandledSignInNote,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    l10n.backupSetupCrossSigningKeyBackupsNote,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  withTooltipBoundary(Tooltip(
                    message: l10n.backupSetupCrossSigningDeviceTooltip,
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _bootstrapCrossSigning,
                      icon: const Icon(Icons.verified_user),
                      label: Text(l10n.devicesSetupCrossSigningTitle),
                    ),
                  )),
                  const SizedBox(height: 4),
                  Text(
                    l10n.backupCrossSigningVerifyOthersNote,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                if (_status?['enabled'] != true) ...[
                  const SizedBox(height: 8),
                  Text(
                    l10n.backupHowItWorksHeading,
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  for (final step in [
                    l10n.backupStep1,
                    l10n.backupStep2,
                    l10n.backupStep3,
                  ])
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text(
                        step,
                        style: TextStyle(
                          fontSize: 12,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
                if (_status?['enabled'] == true || _unsavedKey != null) ...[
                  const SizedBox(height: 8),
                  Tooltip(
                    message: l10n.backupKeyUsedToRestoreTooltip,
                    child: Text(
                      l10n.backupRecoveryKeyFieldLabel,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (_unsavedKey != null) ...[
                    withSemanticsId(
                      BackupIds.backupKeyUnsavedNote,
                      Text(
                        l10n.backupKeyNotSavedYet,
                        key: BackupKeys.backupKeyUnsavedNote,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                    const SizedBox(height: 8),
                    withSemanticsId(
                      BackupIds.backupShowKey,
                      OutlinedButton.icon(
                        key: BackupKeys.backupShowKey,
                        onPressed: _showKeptKey,
                        icon: const Icon(Icons.visibility),
                        label: Text(l10n.backupShowKeyButton),
                      ),
                    ),
                    const SizedBox(height: 8),
                    withSemanticsId(
                      BackupIds.backupCopyKey,
                      OutlinedButton.icon(
                        key: BackupKeys.backupCopyKey,
                        onPressed: _copyKeptKey,
                        icon: const Icon(Icons.copy),
                        label: Text(l10n.backupCopyKeyButton),
                      ),
                    ),
                    const SizedBox(height: 8),
                    withSemanticsId(
                      BackupIds.backupKeySaved,
                      OutlinedButton.icon(
                        key: BackupKeys.backupKeySaved,
                        onPressed: _confirmKeySaved,
                        icon: const Icon(Icons.done),
                        label: Text(l10n.backupKeySavedButton),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ] else ...[
                    withSemanticsId(
                      BackupIds.backupKeyNote,
                      Text(
                        l10n.backupKeyShownOnlyAtCreation,
                        key: BackupKeys.backupKeyNote,
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  withSemanticsId(
                    BackupIds.backupCheckKey,
                    OutlinedButton.icon(
                      key: BackupKeys.backupCheckKey,
                      onPressed: _busy ? null : _checkRecoveryKey,
                      icon: const Icon(Icons.check_circle_outline),
                      label: Text(l10n.backupTestKeyButton),
                    ),
                  ),
                  const SizedBox(height: 8),
                  withSemanticsId(
                    BackupIds.backupNewKey,
                    OutlinedButton.icon(
                      key: BackupKeys.backupNewKey,
                      onPressed: _busy ? null : _createNewKey,
                      icon: const Icon(Icons.key_off),
                      label: Text(l10n.backupNewKeyButton),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    l10n.backupResettingGeneratesNote,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    l10n.backupNeverShareNote,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: 24),
                Text(
                  l10n.backupOnlyWayToRestoreNote,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                withTooltipBoundary(Tooltip(
                  message: l10n.backupProtectsHistoryTooltip,
                  child: Text(
                    l10n.backupOptionalRecommendedNote,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                )),
                const SizedBox(height: 8),
                Text(
                  l10n.backupRestoreAnyDeviceNote2,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
    );
  }
}

/// Asks for the saved recovery key; pops the typed text, or null on cancel.
/// The value stays out of the semantics tree and is obscured.
class _CheckKeyDialog extends StatefulWidget {
  const _CheckKeyDialog();

  @override
  State<_CheckKeyDialog> createState() => _CheckKeyDialogState();
}

class _CheckKeyDialogState extends State<_CheckKeyDialog> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return AlertDialog(
      title: Text(l10n.backupTestKeyButton),
      content: withSemanticsId(
        BackupIds.backupCheckInput,
        hideValueFromSemantics(
          label: l10n.backupRecoveryKeyFieldLabel,
          tapFocuses: _focusNode,
          child: TextField(
            key: BackupKeys.backupCheckInput,
            controller: _controller,
            focusNode: _focusNode,
            autofocus: true,
            obscureText: true,
            decoration: InputDecoration(
              labelText: l10n.backupRecoveryKeyFieldLabel,
            ),
            onSubmitted: (v) => Navigator.pop(context, v),
          ),
        ),
      ),
      actions: [
        Semantics(
          identifier: DialogIds.cancel,
          child: TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.cancel),
          ),
        ),
        withSemanticsId(
          BackupIds.backupCheckConfirm,
          FilledButton(
            key: BackupKeys.backupCheckConfirm,
            onPressed: () => Navigator.pop(context, _controller.text),
            child: Text(l10n.ok),
          ),
        ),
      ],
    );
  }
}
