// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_DEVICES_PAGE
/// purpose: E2EE device management — list, verify, delete devices.
// END_DEVICES_PAGE
import 'dart:async';

import 'package:barechat/barechat/ui/widgets/bc_hover_tip.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/dialogs.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// REQ-MISC-012 (FC #912-adjacent device-management gap): true when
/// [candidateName] (trimmed, case-insensitively) matches the *current*
/// displayed name of some device other than [excludingDeviceId] — either
/// that device's SharedPreferences rename override in [overrides], or its
/// own [BCDevice.displayName]/id fallback (exactly what [BCDevicesPage]
/// itself shows, via `_displayName`). A top-level pure function — rather
/// than inline in `_renameDevice` — specifically so this can be unit-tested
/// directly: [_BCDevicesPageState]'s own `_load()` requires a live,
/// logged-in `BareChatBackend().userId`, which no widget test here has, so
/// driving this check through the real widget isn't practical.
bool deviceNameCollides({
  required List<BCDevice> devices,
  required Map<String, String> overrides,
  required String excludingDeviceId,
  required String candidateName,
}) {
  final candidate = candidateName.trim().toLowerCase();
  return devices.any((d) {
    if (d.deviceId == excludingDeviceId) return false;
    final current = (overrides[d.deviceId] ?? d.displayName ?? d.deviceId)
        .trim()
        .toLowerCase();
    return current == candidate;
  });
}

/// Clears a device's rename override (`device_name_<deviceId>`), if any —
/// used when a device is signed out/deleted so its custom name doesn't
/// linger in SharedPreferences forever. Extracted as its own top-level
/// function for the same testability reason as [deviceNameCollides] above.
Future<void> clearDeviceNameOverride(String deviceId) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.remove('device_name_$deviceId');
}

/// REQ-PLAT-025: VoiceOver-readable label for a device row's leading
/// verified-state icon (green `Icons.verified_user` vs. plain
/// `Icons.devices`) — this icon had no Tooltip at all, while its siblings in
/// the same tile (the "verified"/"report" icons in the title Row, and the
/// "current session" dot next to it) all do. A top-level pure function for
/// the same testability reason as [deviceNameCollides] above: this icon only
/// ever renders inside [_BCDevicesPageState]'s device list, which needs a
/// live, logged-in backend no widget test here has.
String deviceVerifiedTooltip(L10n l10n, bool isVerified) =>
    isVerified ? l10n.devicesVerifiedTooltip : l10n.devicesUnverifiedTooltip;

class BCDevicesPage extends StatefulWidget {
  /// REQ-E2EE-008: when set, this page shows and verifies [otherUserId]'s
  /// devices instead of the signed-in account's own — the previously-
  /// missing "look up and verify another Matrix user's devices" UI (see
  /// member_list.dart's "Verify devices" member-menu entry, the only
  /// current entry point). Null (the default) preserves the original
  /// own-account behaviour used by the Settings > Devices route
  /// unchanged, including all the own-account-only actions (rename/
  /// delete/sign-out-others/access-token) that make no sense for another
  /// user's devices and are hidden below when this is set.
  final String? otherUserId;
  final String? otherDisplayName;
  const BCDevicesPage({super.key, this.otherUserId, this.otherDisplayName});
  @override
  State<BCDevicesPage> createState() => _BCDevicesPageState();
}

class _BCDevicesPageState extends State<BCDevicesPage>
    with ErrorHandler<BCDevicesPage> {
  final _backend = BareChatBackend();
  List<BCDevice> _devices = [];
  Map<String, String> _nameOverrides = {};
  bool _loading = true;
  bool _crossSigningReady = false;

  /// REQ-E2EE-008: true for the normal "manage my own account's devices"
  /// view; false when opened from another member's "Verify devices" menu
  /// entry, in which case rename/delete/sign-out-others/access-token are
  /// all hidden (none of them are meaningful — or authorized — against
  /// someone else's devices; only viewing + SAS-verifying is).
  bool get _isOwnAccount => widget.otherUserId == null;

  /// The account whose devices this page lists — the signed-in user's own
  /// by default, or [BCDevicesPage.otherUserId] when verifying someone
  /// else. barechat_get_devices/barechat_verification_start both already
  /// accept an arbitrary user_id (matrix-sdk's
  /// `Encryption::get_user_devices`/device.request_verification() work the
  /// same for any tracked user, self or not — see lib.rs), so only the
  /// Dart-side UI needed to stop hardcoding the caller's own uid.
  String? get _targetUserId => widget.otherUserId ?? _backend.userId;

  /// REQ-E2EE-001: verification requests from other devices, discovered via
  /// sync while this page is open (see BareChatBackend.verificationIncoming).
  List<Map<String, dynamic>> _incoming = [];
  Timer? _incomingPoll;

  @override
  void initState() {
    super.initState();
    _load();
    _incomingPoll = Timer.periodic(
      const Duration(seconds: 3),
      (_) => _pollIncoming(),
    );
    _pollIncoming();
  }

  @override
  void dispose() {
    _incomingPoll?.cancel();
    super.dispose();
  }

  Future<void> _pollIncoming() async {
    try {
      final incoming = await _backend.verificationIncoming();
      if (mounted) setState(() => _incoming = incoming);
    } catch (e) {
      // Runs every 3s and self-heals on the next tick, so nothing is shown
      // to the user for a single miss — but a *persistent* failure here
      // would otherwise leave "incoming verification requests" silently
      // empty forever with no trace, so keep a diagnostic.
      debugPrint('BCDevicesPage: verificationIncoming poll failed: $e');
    }
  }

  String _verifiedSummary(L10n l10n) {
    final verified = _devices.where((d) => d.isVerified).length;
    final total = _devices.length;
    if (total == 0) return l10n.devicesVerifiedSummaryNone;
    if (verified == total) return l10n.devicesVerifiedSummaryAll(total);
    return l10n.devicesVerifiedSummaryPartial(verified, total);
  }

  /// REQ-E2EE-009: renames [device] server-side via
  /// [BareChatBackend.renameDevice] (matrix-sdk's `Client::rename_device`,
  /// `PUT /_matrix/client/v3/devices/{deviceId}`) so the new name is visible
  /// to every client, not just this one. Used to only write a local
  /// SharedPreferences override — that override is now applied only as an
  /// optimistic, instant UI update while the real request is in flight, and
  /// is superseded by [_load]'s fresh `getDevices` result once it lands
  /// (which will already reflect the new server-side name).
  Future<void> _renameDevice(BCDevice device) async {
    final l10n = L10n.of(context);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => BCInputDialog(
        title: l10n.devicesRenameTooltip,
        label: l10n.devicesDeviceNameLabel,
        hint:
            _nameOverrides[device.deviceId] ??
            device.displayName ??
            device.deviceId,
      ),
    );
    if (name == null || name.trim().isEmpty) return;
    final trimmed = name.trim();
    // Nothing previously checked this against any other device's current
    // name (override or original), so two sessions could end up sharing
    // the exact same displayed name — confusing when trying to tell which
    // one is which (e.g. to know which to sign out). Comparison is
    // case-insensitive so "Bob's Phone" and "bob's phone" still count as
    // the same name.
    final collision = deviceNameCollides(
      devices: _devices,
      overrides: _nameOverrides,
      excludingDeviceId: device.deviceId,
      candidateName: trimmed,
    );
    if (collision) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.devicesNameAlreadyUsed(trimmed))),
        );
      }
      return;
    }
    if (mounted)
      setState(
        () => _nameOverrides = {..._nameOverrides, device.deviceId: trimmed},
      );
    try {
      await _backend.renameDevice(device.deviceId, trimmed);
      // Keep the SharedPreferences override too: it's an instant local
      // fallback for the sliver between this call returning and the next
      // _load()'s getDevices() picking up the server-side name.
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('device_name_${device.deviceId}', trimmed);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.devicesRenamedMessage)));
        _load();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(l10n.devicesRenameFailedMessage(e.toString())),
          ),
        );
        setState(
          () => _nameOverrides = {..._nameOverrides}..remove(device.deviceId),
        );
      }
    }
  }

  String? _displayName(BCDevice d) {
    final override = _nameOverrides[d.deviceId];
    return override ?? d.displayName;
  }

  /// REQ-MISC-009: reveal/copy this session's Matrix access token so it can
  /// be shared with developers or pasted into another Matrix client/tool.
  /// The token is a genuinely sensitive credential — it grants full account
  /// access with no password or 2FA required — so it's gated behind a
  /// confirm dialog before it's ever shown, mirroring how
  /// [BCBackupPage._showRecoveryKey] gates the recovery key. The actual
  /// reveal/copy dialog is [showRevealableSecretDialog] in utils.dart, a
  /// single shared implementation rather than one more inline dialog
  /// builder duplicated per page.
  Future<void> _showAccessToken() async {
    final l10n = L10n.of(context);
    final proceed = await confirmDialog(
      context,
      title: l10n.devicesRevealAccessTokenTitle,
      message: l10n.devicesRevealAccessTokenMessage,
      confirmLabel: l10n.devicesRevealButton,
    );
    if (!proceed || !mounted) return;
    try {
      final token = await _backend.getAccessToken();
      if (!mounted) return;
      if (token == null || token.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.devicesAccessTokenUnavailable)),
        );
        return;
      }
      await showRevealableSecretDialog(
        context,
        title: l10n.devicesYourAccessTokenTitle,
        secret: token,
        warning: l10n.devicesAccessTokenWarning,
        copiedMessage: l10n.devicesAccessTokenCopiedMessage,
      );
    } catch (e) {
      if (mounted) showError(e);
    }
  }

  Future<void> _deleteDevice(BCDevice device) async {
    final l10n = L10n.of(context);
    final name = _displayName(device) ?? device.deviceId;
    final isCurrent = device.deviceId == _backend.userId;
    final message = isCurrent
        ? l10n.devicesSignOutConfirmCurrent(name, device.deviceId)
        : l10n.devicesSignOutConfirm(name, device.deviceId);
    final confirmed = await confirmDialog(
      context,
      title: l10n.devicesSignOutTitle,
      message: message,
      confirmLabel: l10n.devicesSignOutButton,
      destructive: true,
    );
    if (!confirmed) return;
    try {
      await _backend.deleteDevice(device.deviceId);
      // Clear the renamed-device override left behind in SharedPreferences
      // — previously this key was never removed, so it stuck around
      // forever under `device_name_<the deleted deviceId>`. Device IDs are
      // never reissued by a homeserver in practice, so this was never a
      // functional collision risk, but it's a real, unbounded leak of
      // stale preference keys, and cleaning it up here is what stops a
      // deleted device's old custom name from ever resurfacing at all.
      await clearDeviceNameOverride(device.deviceId);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.devicesSignedOutMessage)));
        setState(() {
          _nameOverrides = {..._nameOverrides}..remove(device.deviceId);
        });
        _load();
      }
    } on UiaRequiredException {
      // REQ-E2EE-009: the homeserver requires the account password (User-
      // Interactive Auth) to delete a device — prompt for it and retry,
      // mirroring BCBackupPage._bootstrapWithUiaPrompt's exact pattern for
      // the same UIA_REQUIRED sentinel.
      if (!mounted) return;
      final password = await showDialog<String>(
        context: context,
        builder: (ctx) => BCInputDialog(
          title: l10n.devicesConfirmPasswordTitle,
          label: l10n.password,
          hint: l10n.devicesUiaHintSignOut,
          obscureText: true,
        ),
      );
      if (password == null || password.isEmpty) return;
      try {
        await _backend.deleteDeviceWithPassword(device.deviceId, password);
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(l10n.devicesSignedOutMessage)));
          _load();
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(l10n.userSettingsFailed(e.toString()))),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.userSettingsFailed(e.toString()))),
        );
      }
    }
  }

  void _showVerifyHint() {
    final l10n = L10n.of(context);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.devicesWhyVerifyTitle),
        content: Text(l10n.devicesWhyVerifyExplanation),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l10n.ok)),
        ],
      ),
    );
  }

  /// REQ-E2EE-001 / REQ-E2EE-008: start a real interactive SAS verification
  /// (emoji comparison) with [deviceId] belonging to [_targetUserId] — the
  /// signed-in account's own uid on the normal Devices page, or another
  /// member's uid when this page was opened from member_list.dart's
  /// "Verify devices" entry. Previously this always passed the CALLER's own
  /// uid to barechat_verification_start regardless of whose device list was
  /// being shown — harmless while this page only ever showed the caller's
  /// own devices, but it would have silently targeted the wrong account's
  /// device (device_id collisions aside, `get_device(&my_uid, did)` would
  /// just fail to find a same-numbered device under the wrong user and
  /// return "device not found") the moment cross-user verification became
  /// reachable at all.
  Future<void> _verifyDevice(String deviceId) async {
    final uid = _targetUserId;
    if (uid == null) return;
    try {
      await _backend.verificationStart(uid, deviceId);
    } catch (e) {
      if (mounted) showError(e, label: L10n.of(context).verifyStart);
      return;
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => BCSasVerificationDialog(backend: _backend),
    );
    await _pollIncoming();
    await _load();
  }

  /// Accept an incoming request (from another device) and drive it through
  /// the same emoji-comparison dialog.
  Future<void> _acceptIncoming(Map<String, dynamic> req) async {
    final userId = req['user_id']?.toString() ?? '';
    final flowId = req['flow_id']?.toString() ?? '';
    try {
      await _backend.verificationAccept(userId, flowId);
    } catch (e) {
      if (mounted)
        showError(e, label: L10n.of(context).devicesAcceptVerificationLabel);
      return;
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => BCSasVerificationDialog(backend: _backend),
    );
    await _pollIncoming();
    await _load();
  }

  void _ignoreIncoming(Map<String, dynamic> req) {
    setState(
      () => _incoming = _incoming
          .where((r) => r['flow_id'] != req['flow_id'])
          .toList(),
    );
  }

  Future<void> _showDeviceInfo(BCDevice d) async {
    final l10n = L10n.of(context);
    final isCurrent = d.deviceId == _backend.userId;
    final name = _displayName(d);
    final renamed = _nameOverrides.containsKey(d.deviceId);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.devicesInfoTitle),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              renamed
                  ? l10n.devicesRenamedLabel(name ?? d.deviceId)
                  : (name ?? d.deviceId),
              style: Theme.of(ctx).textTheme.titleSmall,
            ),
            const SizedBox(height: 8),
            SelectableText(
              d.deviceId,
              style: const TextStyle(fontFamily: 'monospace'),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Icon(
                  d.isVerified ? Icons.verified_user : Icons.devices,
                  size: 18,
                  color: d.isVerified
                      ? BCPalette.of(context).acc
                      : Theme.of(ctx).colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Text(
                  d.isVerified
                      ? l10n.devicesVerifiedTooltip
                      : l10n.devicesUnverifiedTooltip,
                ),
              ],
            ),
            if (isCurrent) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(
                    Icons.phone_iphone,
                    size: 18,
                    color: Theme.of(ctx).colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Text(l10n.devicesCurrentSessionLabel),
                ],
              ),
            ],
            const SizedBox(height: 12),
            Text(
              d.isVerified
                  ? l10n.devicesTrustedExplanation
                  : l10n.devicesVerifyToTrustExplanation,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(ctx).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l10n.close),
          ),
        ],
      ),
    );
  }

  Future<void> _signOutOthers() async {
    final l10n = L10n.of(context);
    final uid = _backend.userId;
    if (uid == null) return;
    final others = _devices.where((d) => d.deviceId != uid).toList();
    if (others.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.devicesNoOtherDevices)));
      }
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.devicesSignOutOthersTitle),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.devicesSignOutOthersMessage(others.length)),
            const SizedBox(height: 8),
            Text(
              l10n.devicesSignOutImmediateNote,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(ctx).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
            ),
            child: Text(l10n.devicesSignOutAllButton),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    var failed = 0;
    for (final d in others) {
      try {
        await _backend.deleteDevice(d.deviceId);
      } catch (_) {
        failed++;
      }
    }
    if (mounted) {
      final done = others.length - failed;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            failed == 0
                ? l10n.devicesAllOthersSignedOut
                : l10n.devicesSignedOutCount(done, others.length),
          ),
        ),
      );
      _load();
    }
  }

  Future<void> _refresh() async {
    final l10n = L10n.of(context);
    await _load();
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.devicesRefreshedMessage)));
    }
  }

  Future<void> _load() async {
    final targetUid = _targetUserId;
    if (targetUid == null) return;
    try {
      final fetched = await _backend.getDevices(targetUid);
      fetched.sort((a, b) {
        final aCurrent = a.deviceId == targetUid ? 0 : 1;
        final bCurrent = b.deviceId == targetUid ? 0 : 1;
        if (aCurrent != bCurrent) return aCurrent - bCurrent;
        return (a.isVerified ? 1 : 0) - (b.isVerified ? 1 : 0);
      });
      final devices = fetched;
      final prefs = await SharedPreferences.getInstance();
      final overrides = <String, String>{};
      for (final d in devices) {
        final name = prefs.getString('device_name_${d.deviceId}');
        if (name != null) overrides[d.deviceId] = name;
      }
      // REQ-E2EE-008: cross-signing readiness is about the VIEWER's own
      // account (can *I* actually run a verification?), not whichever
      // account's devices happen to be on screen — keep this keyed off my
      // own uid even when viewing another member's devices via
      // [_isOwnAccount] == false.
      final myUid = _backend.userId;
      // Ask the SDK first. `crossSigningStatus()` wraps matrix-sdk's own
      // `encryption().cross_signing_status()` and reports which cross-signing
      // keys this account actually has; `has_master` is the one that answers
      // "is cross-signing set up at all".
      //
      // Why this matters: readiness used to be read ONLY from the
      // `cross_signing_set_up_<uid>` preference below, which is written when
      // THIS device performs the setup. Set cross-signing up on another
      // device and the flag here stays false, so the UI told the user their
      // account had no cross-signing while the server disagreed. Found on
      // 2026-08-26 by scripts/check_backend_reachability.py, which flagged
      // `crossSigningStatus` as declared, implemented over FFI, forwarded —
      // and called from nowhere.
      //
      // The local flag and the backup check stay as fallbacks, OR'd in, for
      // the case where the SDK call fails (offline, not-logged-in, an older
      // store): a stale `true` is better than falsely telling a user with
      // working cross-signing that they have none.
      var ready = false;
      try {
        final status = await _backend.crossSigningStatus();
        ready = status['has_master'] == true;
      } catch (_) {
        // Fall through to the local signals below.
      }
      if (!ready) {
        ready =
            myUid != null &&
            (prefs.getBool('cross_signing_set_up_$myUid') ?? false);
      }
      if (!ready) {
        try {
          final backup = await _backend.backupState();
          if (backup['enabled'] == true) ready = true;
        } catch (_) {
          // Last of three OR'd fallback signals (crossSigningStatus, the
          // local prefs flag, then this) — if it fails, `ready` simply stays
          // whatever the earlier signals already decided, which is exactly
          // the intended "stale but not falsely-negative" behaviour above.
        }
      }
      if (mounted)
        setState(() {
          _devices = devices;
          _nameOverrides = overrides;
          _crossSigningReady = ready;
          _loading = false;
        });
    } catch (e) {
      if (mounted) setState(() => _loading = false);
      showError(e);
    }
  }

  /// FC #2897: set up cross-signing + key backup (once).
  ///
  /// REQ-AUTH-026: this is a second, independent entry point onto the same
  /// `bootstrapCrossSigning()` operation backup_page.dart's
  /// `_bootstrapWithUiaPrompt` already handles (retry with the account
  /// password when the homeserver requires User-Interactive Auth for it).
  /// Previously this call site had no such handling at all, so a homeserver
  /// requiring UIA here hit a dead-end error with no way to supply the
  /// password — this mirrors that same retry so the Devices page isn't a
  /// second, unhandled path onto a UIA-required operation.
  Future<void> _setupCrossSigning() async {
    final l10n = L10n.of(context);
    final confirmed = await confirmDialog(
      context,
      title: l10n.devicesSetupCrossSigningTitle,
      message: l10n.devicesSetupCrossSigningMessage,
      confirmLabel: l10n.devicesSetUpButton,
    );
    if (!confirmed) return;
    try {
      await _backend.bootstrapCrossSigning();
    } on UiaRequiredException {
      if (!mounted) return;
      final password = await showDialog<String>(
        context: context,
        builder: (ctx) => BCInputDialog(
          title: l10n.devicesConfirmPasswordTitle,
          label: l10n.password,
          hint: l10n.devicesUiaHintCrossSigning,
          obscureText: true,
        ),
      );
      if (password == null || password.isEmpty) return;
      try {
        await _backend.bootstrapCrossSigningWithPassword(password);
      } catch (e) {
        if (mounted)
          showError(e, label: l10n.devicesCrossSigningSetupFailedLabel);
        return;
      }
    } catch (e) {
      if (mounted)
        showError(e, label: l10n.devicesCrossSigningSetupFailedLabel);
      return;
    }
    final uid = _backend.userId;
    if (uid != null) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('cross_signing_set_up_$uid', true);
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.devicesCrossSigningSetUpMessage)),
      );
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    final hasUnverified = _devices.any((d) => !d.isVerified);
    final unverifiedCount = _devices.where((d) => !d.isVerified).length;
    final uid = _backend.userId;
    final currentDevices = <BCDevice>[];
    final verifiedDevices = <BCDevice>[];
    final otherDevices = <BCDevice>[];
    for (final d in _devices) {
      if (d.deviceId == uid) {
        currentDevices.add(d);
      } else if (d.isVerified) {
        verifiedDevices.add(d);
      } else {
        otherDevices.add(d);
      }
    }
    final sortedDevices = [
      ...currentDevices,
      ...verifiedDevices,
      ...otherDevices,
    ];
    return Scaffold(
      appBar: AppBar(
        title: Semantics(
          header: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.devices),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Tooltip(
                      message: _isOwnAccount
                          ? l10n.devicesOwnAccountTooltip
                          : l10n.devicesOtherAccountTooltip(
                              widget.otherDisplayName ??
                                  widget.otherUserId ??
                                  '',
                            ),
                      child: Text(
                        _isOwnAccount
                            ? l10n.devicesTitleOwn(_devices.length)
                            : l10n.devicesTitleOther(
                                widget.otherDisplayName ??
                                    widget.otherUserId ??
                                    '',
                                _devices.length,
                              ),
                      ),
                    ),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(left: 32),
                child: BCHoverTip(
                  semanticsTooltip: true,
                  message: _isOwnAccount
                      ? l10n.devicesTrustSubtitleOwn
                      // REQ-E2EE-008: cross-user verification — previously
                      // there was no way to look up or verify another
                      // Matrix user's devices at all; devices_page.dart only
                      // ever targeted the signed-in account's own uid.
                      : l10n.devicesTrustSubtitleOther,
                  child: Text(
                    _isOwnAccount
                        ? l10n.devicesCountSignedIn(_devices.length)
                        : l10n.devicesCountFound(_devices.length),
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
            icon: const Icon(Icons.refresh),
            tooltip: l10n.devicesReloadTooltip,
            onPressed: _refresh,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _devices.isEmpty
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    l10n.devicesEmptyTitle,
                    style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    l10n.devicesEmptySubtitle,
                    style: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(8),
              children: [
                for (final req in _incoming)
                  Card(
                    color: theme.colorScheme.primaryContainer.withValues(
                      alpha: 0.4,
                    ),
                    child: ListTile(
                      leading: Icon(
                        Icons.verified_user_outlined,
                        color: theme.colorScheme.primary,
                      ),
                      title: Text(
                        l10n.devicesIncomingRequestTitle(
                          req['device_id']?.toString() ??
                              l10n.devicesAnotherDeviceFallback,
                        ),
                      ),
                      subtitle: Text(l10n.devicesIncomingRequestSubtitle),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          TextButton(
                            onPressed: () => _ignoreIncoming(req),
                            child: Text(l10n.devicesIgnoreButton),
                          ),
                          FilledButton(
                            onPressed: () => _acceptIncoming(req),
                            child: Text(l10n.accept),
                          ),
                        ],
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Text(
                    l10n.devicesManageDescription,
                    style: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Text(
                    l10n.devicesManageDescription2,
                    style: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Text(
                    l10n.devicesSyncKeysNote,
                    style: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Text(
                    l10n.devicesSyncMessagesNote,
                    style: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Text(
                    l10n.devicesSessionLivesNote,
                    style: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Text(
                    l10n.devicesTapInfoIconNote,
                    style: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ),
                // REQ-E2EE-012: 'showUnverifiedDevicesWarning' still
                // gates whether this shows at all (unchanged — that's a
                // separate, pre-existing on/off toggle). What's new is
                // 'compactUnverifiedDevicesWarning': when the user has
                // that on, the alarming full-sentence banner collapses
                // to a small badge instead — still visible, still names
                // the count, so the security signal isn't lost, just
                // less prominent (the requirement's own "reduce
                // notification clutter while maintaining security
                // awareness" — a badge satisfies both halves; disabling
                // the warning outright above only satisfies the first).
                if (hasUnverified &&
                    AppState().boolOf(SettingKeys.showUnverifiedDevicesWarning))
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4,
                    ),
                    child: AppState().boolOf(SettingKeys.compactUnverifiedDevicesWarning)
                        ? Align(
                            alignment: Alignment.centerLeft,
                            child: Tooltip(
                              message: l10n.devicesUnverifiedWarning(
                                unverifiedCount,
                              ),
                              child: Chip(
                                visualDensity: VisualDensity.compact,
                                materialTapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                                avatar: Icon(
                                  Icons.shield_outlined,
                                  size: 14,
                                  color: theme.colorScheme.error,
                                ),
                                label: Text(
                                  l10n.devicesUnverifiedBadge(unverifiedCount),
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                ),
                              ),
                            ),
                          )
                        : Tooltip(
                            message: l10n.devicesUnverifiedSessionsTooltip,
                            child: Text(
                              l10n.devicesUnverifiedWarning(unverifiedCount),
                              style: TextStyle(
                                color: theme.colorScheme.onSurfaceVariant,
                                fontSize: 12,
                              ),
                            ),
                          ),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Tooltip(
                    message: l10n.devicesCurrentSessionTooltip,
                    child: Text(
                      l10n.devicesCurrentSessionAtTop,
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 12,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Text(
                    l10n.devicesRenameExampleNote,
                    style: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Text(
                    l10n.devicesNameEditableNote,
                    style: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Text(
                    l10n.devicesCanRenameNote,
                    style: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Text(
                    l10n.devicesAlsoCalledSessionNote,
                    style: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Text(
                    l10n.devicesSessionsAlsoCalledNote,
                    style: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ),
                // REQ-E2EE-008: bootstrapping cross-signing is an
                // operation on the VIEWER's own account — it makes no
                // sense (and isn't offered) on the read-only "verify
                // someone else's devices" view.
                if (_isOwnAccount)
                  Tooltip(
                    message: l10n.devicesSignInElsewhereTooltip,
                    child: Card(
                      child: ListTile(
                        leading: Icon(
                          Icons.verified_user_outlined,
                          color: theme.colorScheme.primary,
                        ),
                        title: Text(l10n.devicesSetupCrossSigningTitle),
                        subtitle: hasUnverified
                            ? Text(
                                l10n.devicesSetupCrossSigningSubtitleUnverified,
                              )
                            : Text(
                                l10n.devicesSetupCrossSigningSubtitleDefault,
                              ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: _setupCrossSigning,
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Text(
                    l10n.devicesSignInElsewhereNote,
                    style: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Text(
                    l10n.devicesCrossSigningSingleCheckNote,
                    style: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Text(
                    l10n.devicesVerificationMethodNote,
                    style: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Text(
                    l10n.devicesVerifyingProvesNote,
                    style: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Text(
                    l10n.devicesEmojiPairsNote,
                    style: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Text(
                    l10n.devicesCrossSigningProtectsNote,
                    style: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Text(
                    l10n.devicesCrossSigningTiesNote,
                    style: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Text(
                            l10n.devicesCountLabel(_devices.length),
                            style: TextStyle(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Tooltip(
                            message: l10n.devicesVerifiedOnAccountTooltip,
                            child: Chip(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                              ),
                              label: Text(
                                l10n.devicesVerifiedCountLabel(
                                  _devices.where((d) => d.isVerified).length,
                                ),
                                style: const TextStyle(fontSize: 11),
                              ),
                              backgroundColor: BCPalette.of(context).acc.withValues(
                                alpha: 0.12,
                              ),
                              side: BorderSide.none,
                              avatar: Icon(
                                Icons.verified_user,
                                size: 14,
                                color: BCPalette.of(context).acc,
                              ),
                            ),
                          ),
                        ],
                      ),
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          l10n.devicesVerifiedTrustKeysNote,
                          style: TextStyle(
                            color: theme.colorScheme.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      BCHoverTip(
                        semanticsTooltip: true,
                        message: l10n.devicesTrustedSessionsTooltip,
                        child: Text(
                          _verifiedSummary(l10n),
                          style: TextStyle(
                            color: theme.colorScheme.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          l10n.devicesVerifiedTrustedKeysNote2,
                          style: TextStyle(
                            color: theme.colorScheme.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          l10n.devicesVerifiedTrustedNote,
                          style: TextStyle(
                            color: theme.colorScheme.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          l10n.devicesVerifiedShowCheckNote,
                          style: TextStyle(
                            color: theme.colorScheme.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          l10n.devicesVerifiedSyncHistoryNote,
                          style: TextStyle(
                            color: theme.colorScheme.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          l10n.devicesVerifiedDecryptOldHistoryNote,
                          style: TextStyle(
                            color: theme.colorScheme.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          l10n.devicesEncryptedReadableNote,
                          style: TextStyle(
                            color: theme.colorScheme.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      if (hasUnverified)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            l10n.devicesSomeNotVerifiedNote,
                            style: TextStyle(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontSize: 12,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (hasUnverified && !_crossSigningReady)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.info_outline,
                          size: 14,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            l10n.devicesVerificationRequiresCrossSigningNote,
                            style: TextStyle(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (_devices.isNotEmpty && _devices.every((d) => d.isVerified))
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      children: [
                        Icon(
                          Icons.check_circle_outline,
                          size: 14,
                          color: BCPalette.of(context).acc,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          l10n.devicesAllVerifiedLabel,
                          style: TextStyle(color: BCPalette.of(context).acc, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                Tooltip(
                  message: l10n.devicesWhatVerificationMeansTooltip,
                  child: TextButton(
                    onPressed: _showVerifyHint,
                    child: Text(
                      hasUnverified
                          ? l10n.devicesWhyVerifyCount(unverifiedCount)
                          : l10n.devicesWhyVerifyTitle,
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                if (hasUnverified)
                  Padding(
                    padding: const EdgeInsets.only(
                      left: 12,
                      right: 12,
                      bottom: 4,
                    ),
                    child: Text(
                      l10n.devicesVerifyFromAnotherSessionNote,
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ),
                if (hasUnverified)
                  Padding(
                    padding: const EdgeInsets.only(
                      left: 12,
                      right: 12,
                      bottom: 4,
                    ),
                    child: Text(
                      l10n.devicesVerifyFromTrustedDeviceNote,
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ),
                if (hasUnverified)
                  Padding(
                    padding: const EdgeInsets.only(
                      left: 12,
                      right: 12,
                      bottom: 4,
                    ),
                    child: Text(
                      l10n.devicesCompareEmojiNote,
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ),
                if (currentDevices.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 2),
                    child: Text(
                      l10n.devicesCurrentSessionHeading,
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                if (currentDevices.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                    child: Text(
                      l10n.devicesGreenDotNote,
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ...sortedDevices.map((d) {
                  final isCurrent =
                      d.deviceId == _backend.userId; // approximate
                  final name = _displayName(d);
                  final renamed = _nameOverrides.containsKey(d.deviceId);
                  return Tooltip(
                    message: isCurrent
                        ? l10n.devicesThisDeviceNowTooltip
                        : l10n.devicesDetailsTooltip,
                    child: Card(
                      color: isCurrent
                          ? theme.colorScheme.surfaceContainerLow
                          : null,
                      child: ListTile(
                        leading: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // REQ-PLAT-025: this leading icon had no
                            // Tooltip, while its siblings in the same
                            // tile (the "verified"/"report" icons in the
                            // title Row below, and the "current session"
                            // dot next to it) all do.
                            Tooltip(
                              message: deviceVerifiedTooltip(
                                l10n,
                                d.isVerified,
                              ),
                              child: Icon(
                                d.isVerified
                                    ? Icons.verified_user
                                    : Icons.devices,
                                color: d.isVerified
                                    ? BCPalette.of(context).acc
                                    : theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            if (isCurrent) ...[
                              const SizedBox(width: 4),
                              Tooltip(
                                message: l10n.devicesCurrentSessionLabel,
                                child: Container(
                                  width: 10,
                                  height: 10,
                                  decoration: BoxDecoration(
                                    color: BCPalette.of(context).acc,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        title: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: BCHoverTip(
                                semanticsTooltip: true,
                                message: d.deviceId,
                                child: Text(
                                  renamed
                                      ? L10n.of(context).devicesRenamedLabel(name ?? d.deviceId)
                                      : (name ?? d.deviceId),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: d.isVerified
                                      ? null
                                      : TextStyle(
                                          color: theme
                                              .colorScheme
                                              .onSurfaceVariant,
                                        ),
                                ),
                              ),
                            ),
                            if (d.isVerified) ...[
                              const SizedBox(width: 6),
                              BCHoverTip(
                                semanticsTooltip: true,
                                message: l10n.devicesThisDeviceVerifiedTooltip,
                                child: Icon(
                                  Icons.verified,
                                  size: 16,
                                  color: BCPalette.of(context).acc,
                                ),
                              ),
                            ],
                            if (!d.isVerified) ...[
                              const SizedBox(width: 6),
                              BCHoverTip(
                                semanticsTooltip: true,
                                message:
                                    l10n.devicesVerifyFromAnotherDeviceTooltip,
                                child: Icon(
                                  Icons.report,
                                  size: 14,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                            if (isCurrent) ...[
                              const SizedBox(width: 6),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Tooltip(
                                    message:
                                        l10n.devicesThisIsYourDeviceTooltip,
                                    child: Text(
                                      l10n.devicesThisIsYourDeviceTooltip,
                                      style: TextStyle(
                                        color: theme.colorScheme.primary,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 2),
                                  IconButton(
                                    icon: const Icon(Icons.copy, size: 16),
                                    visualDensity: VisualDensity.compact,
                                    tooltip: l10n.devicesCopyDeviceIdTooltip,
                                    onPressed: () {
                                      Clipboard.setData(
                                        ClipboardData(text: d.deviceId),
                                      );
                                      ScaffoldMessenger.of(
                                        context,
                                      ).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            l10n.devicesDeviceIdCopiedMessage,
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: SelectableText(
                                    renamed
                                        ? l10n.devicesIdLabelRenamed(d.deviceId)
                                        : l10n.devicesIdLabel(d.deviceId),
                                  ),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.copy, size: 16),
                                  visualDensity: VisualDensity.compact,
                                  tooltip: l10n.devicesCopyDeviceIdTooltip,
                                  onPressed: () {
                                    Clipboard.setData(
                                      ClipboardData(text: d.deviceId),
                                    );
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          l10n.devicesDeviceIdCopiedMessage,
                                        ),
                                      ),
                                    );
                                  },
                                ),
                                Text(
                                  d.isVerified
                                      ? l10n.devicesVerifiedSuffix
                                      : l10n.devicesUnverifiedSuffix,
                                  style: TextStyle(
                                    color: theme.colorScheme.onSurfaceVariant,
                                    fontStyle: FontStyle.italic,
                                  ),
                                ),
                              ],
                            ),
                            if (isCurrent && !d.isVerified)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  l10n.devicesVerifyFromAnotherDeviceTooltip,
                                  style: TextStyle(
                                    color: theme.colorScheme.onSurfaceVariant,
                                    fontSize: 12,
                                    fontStyle: FontStyle.italic,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (!d.isVerified)
                              BCHoverTip(
                                semanticsTooltip: true,
                                message: l10n.devicesTrustThisDeviceTooltip,
                                child: TextButton(
                                  onPressed: () => _verifyDevice(d.deviceId),
                                  child: Text(
                                    l10n.devicesVerifyButton,
                                    style: TextStyle(
                                      color: theme.colorScheme.error,
                                    ),
                                  ),
                                ),
                              ),
                            IconButton(
                              icon: const Icon(Icons.info_outline, size: 18),
                              tooltip: l10n.devicesInfoTitle,
                              onPressed: () => _showDeviceInfo(d),
                            ),
                            // REQ-E2EE-008: rename/delete only ever make
                            // sense (and are only ever authorized by the
                            // homeserver) against the VIEWER's own devices
                            // — hidden entirely on the read-only "verify
                            // someone else's devices" view.
                            if (_isOwnAccount)
                              IconButton(
                                icon: const Icon(Icons.edit_outlined, size: 18),
                                tooltip: l10n.devicesRenameTooltip,
                                onPressed: () => _renameDevice(d),
                              ),
                            if (_isOwnAccount && !isCurrent)
                              IconButton(
                                icon: const Icon(
                                  Icons.delete_outline,
                                  size: 18,
                                ),
                                tooltip: l10n.devicesSignOutThisTooltip,
                                onPressed: () => _deleteDevice(d),
                              ),
                          ],
                        ),
                      ),
                    ),
                  );
                }),
                // REQ-E2EE-008: sign-out-others and the access-token
                // reveal are both operations on the VIEWER's own
                // account/session — hidden entirely (along with their
                // explanatory copy below, which otherwise reads as if
                // self-service sign-out is available here) on the
                // read-only "verify someone else's devices" view.
                if (_isOwnAccount) ...[
                  const SizedBox(height: 8),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Tooltip(
                      message: l10n.devicesKeepOnlySessionTooltip,
                      child: OutlinedButton.icon(
                        onPressed: _signOutOthers,
                        icon: const Icon(Icons.logout),
                        label: Text(l10n.devicesSignOutAllOthersButton),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: theme.colorScheme.error,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Text(
                      l10n.devicesSignOutRemovesAccessNote,
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Text(
                      l10n.devicesSignOutNeedsPasswordNote,
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Text(
                      l10n.devicesRemovingSignsOutNote,
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Text(
                      l10n.devicesWhereSignedInNote,
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Text(
                      l10n.devicesSessionsExpireNote,
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Text(
                      l10n.devicesRemoveOldNote,
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Text(
                      l10n.devicesSignOutLostNote,
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Text(
                      l10n.devicesUnrecognizedSessionsNote,
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                    child: Text(
                      l10n.devicesAdvancedHeading,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.vpn_key_outlined),
                      title: Text(l10n.loginAccessTokenLabel),
                      subtitle: Text(l10n.devicesRevealAccessTokenSubtitle),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: _showAccessToken,
                    ),
                  ),
                ],
              ],
            ),
    );
  }
}

/// REQ-E2EE-001 / REQ-CHAT-050: drives one interactive SAS verification —
/// polls [BareChatBackend.verificationStatus] and renders the emoji
/// comparison, confirm/mismatch, and a specific human-readable status on
/// cancel or failure (not a blank screen or a raw exception).
class BCSasVerificationDialog extends StatefulWidget {
  final BareChatBackend backend;
  const BCSasVerificationDialog({super.key, required this.backend});

  @override
  State<BCSasVerificationDialog> createState() =>
      _BCSasVerificationDialogState();
}

class _BCSasVerificationDialogState extends State<BCSasVerificationDialog> {
  Timer? _poll;
  Map<String, dynamic> _status = const {'phase': 'requested'};
  bool _acting = false;

  static const _terminalPhases = {
    'done',
    'cancelled',
    'unsupported_method',
    'none',
  };

  @override
  void initState() {
    super.initState();
    _tick();
    _poll = Timer.periodic(const Duration(milliseconds: 500), (_) => _tick());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _tick() async {
    if (_acting) return;
    try {
      final status = await widget.backend.verificationStatus();
      if (!mounted) return;
      setState(() => _status = status);
      if (_terminalPhases.contains(status['phase'])) _poll?.cancel();
    } catch (_) {
      // A transient poll failure isn't fatal — keep polling.
    }
  }

  /// REQ-E2EE-001: [verificationConfirm]/[verificationMismatch] each assert a
  /// security-relevant fact to the other device ("these emoji matched" /
  /// "they didn't"). Silently swallowing a failure here used to leave the
  /// device *unverified* while the dialog just quietly stopped acting —
  /// nothing told the user their tap didn't take effect, so they could walk
  /// away believing verification had gone through. Report the failure
  /// specifically and keep the dialog open on the current phase so the user
  /// can retry, instead of pretending the tap succeeded.
  Future<void> _confirm() async {
    setState(() => _acting = true);
    try {
      await widget.backend.verificationConfirm();
    } catch (e) {
      if (mounted) {
        final l10n = L10n.of(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              l10n.devicesVerificationActionFailedMessage(e.toString()),
            ),
          ),
        );
      }
    }
    if (mounted) setState(() => _acting = false);
  }

  Future<void> _mismatch() async {
    setState(() => _acting = true);
    try {
      await widget.backend.verificationMismatch();
    } catch (e) {
      if (mounted) {
        final l10n = L10n.of(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              l10n.devicesVerificationActionFailedMessage(e.toString()),
            ),
          ),
        );
      }
    }
    if (mounted) setState(() => _acting = false);
  }

  Future<void> _cancel() async {
    setState(() => _acting = true);
    try {
      await widget.backend.verificationCancel();
    } catch (e) {
      // Best-effort: the user is leaving the dialog either way, so we still
      // pop below rather than trap them here over a cancel that failed to
      // reach the server. Recorded for a maintainer, not the user, since
      // there is nothing actionable for them to do about a cancel.
      debugPrint('BCSasVerificationDialog: verificationCancel failed: $e');
    }
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final phase = _status['phase']?.toString() ?? 'none';
    return AlertDialog(
      title: Text(l10n.devicesVerifyDeviceDialogTitle),
      content: _content(context, l10n, phase),
      actions: _actions(l10n, phase),
    );
  }

  Widget _content(BuildContext context, L10n l10n, String phase) {
    switch (phase) {
      case 'requested':
      case 'ready':
        return _Busy(l10n.devicesWaitingAccept);
      case 'sas_started':
      case 'accepted':
        return _Busy(l10n.devicesSettingUpVerification);
      case 'emoji':
        final emojis = (_status['emojis'] as List?)?.cast<String>() ?? const [];
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.devicesCompareEmojiPrompt),
            const SizedBox(height: 12),
            Wrap(
              spacing: 16,
              runSpacing: 12,
              children: [
                for (final e in emojis)
                  SizedBox(
                    width: 72,
                    child: Column(
                      children: [
                        Text(
                          e.split(' ').first,
                          style: const TextStyle(fontSize: 28),
                        ),
                        Text(
                          e.split(' ').skip(1).join(' '),
                          style: const TextStyle(fontSize: 11),
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ],
        );
      case 'confirmed':
        return _Busy(l10n.devicesWaitingConfirm);
      case 'done':
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.verified_user, color: BCPalette.of(context).acc),
            const SizedBox(width: 12),
            Expanded(child: Text(l10n.devicesVerifiedExclaim)),
          ],
        );
      case 'cancelled':
        // REQ-CHAT-050: a specific, human-readable status — "Verification
        // cancelled" for a plain cancel, "Verification failed: <reason>"
        // for an actual mismatch/failure — not a blank screen or stack trace.
        final text = verificationCancelMessage(_status['reason']?.toString(), l10n);
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.error_outline,
              color: Theme.of(context).colorScheme.error,
            ),
            const SizedBox(width: 12),
            Expanded(child: Text(text)),
          ],
        );
      case 'unsupported_method':
        return Text(l10n.devicesUnsupportedMethodError);
      default:
        return Text(l10n.devicesLostTrackError);
    }
  }

  List<Widget> _actions(L10n l10n, String phase) {
    switch (phase) {
      case 'emoji':
        return [
          TextButton(
            onPressed: _acting ? null : _mismatch,
            child: Text(l10n.theyDontMatch),
          ),
          FilledButton(
            onPressed: _acting ? null : _confirm,
            child: Text(l10n.theyMatch),
          ),
        ];
      case 'done':
      case 'cancelled':
      case 'unsupported_method':
      case 'none':
        return [
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.close),
          ),
        ];
      default:
        return [
          TextButton(
            onPressed: _acting ? null : _cancel,
            child: Text(l10n.cancel),
          ),
        ];
    }
  }
}

class _Busy extends StatelessWidget {
  final String label;
  const _Busy(this.label);

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      const SizedBox(
        width: 20,
        height: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
      const SizedBox(width: 12),
      Expanded(child: Text(label)),
    ],
  );
}
