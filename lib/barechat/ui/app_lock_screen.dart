// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_APP_LOCK_SCREEN
/// purpose: PIN + biometric app-lock UI — REQ-MISC-002
///   (biometric_app_unlock_req), REQ-PLAT-017
///   (manages_password_and_pin_credentials_req), REQ-PLAT-018
///   (mobile_biometric_app_lock_req).
/// intent: Every screen here is a plain Scaffold built from
///   Theme.of(context) — the same theme MaterialApp resolved for the rest
///   of the app (including dark/OLED/accent-color overrides) — instead of a
///   bespoke, unstyled screen (REQ-THEME-008 / REQ-THEME-009).
/// END_APP_LOCK_SCREEN
import 'dart:async';

import 'package:barechat/barechat/app/app_lock_usecase.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/utils.dart' show withSemanticsId;
import 'package:barechat/barechat/ui/widgets/pin_pad.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// Shown on launch/resume while app lock is enabled. Unlocks via PIN or,
/// when enabled and available on this device, biometrics.
class AppLockScreen extends StatefulWidget {
  final VoidCallback onUnlocked;
  const AppLockScreen({required this.onUnlocked, super.key});

  @override
  State<AppLockScreen> createState() => _AppLockScreenState();
}

class _AppLockScreenState extends State<AppLockScreen>
    with WidgetsBindingObserver {
  final AppLockUseCase _lock = AppLockUseCase();
  final BiometricUseCase _biometric = BiometricUseCase();
  String _pin = '';
  String? _error;
  bool _checking = false;
  bool _biometricAvailable = false;
  bool _forgot = false;
  Duration _wait = Duration.zero;
  Timer? _tick;
  bool _offerOnReturn = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_readPause());
    // A hidden window asks for nothing: the prompt waits until it is back.
    final now = WidgetsBinding.instance.lifecycleState;
    if (now == null || now == AppLifecycleState.resumed) {
      unawaited(_maybeOfferBiometric());
    } else {
      _offerOnReturn = true;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _offerOnReturn) {
      _offerOnReturn = false;
      unawaited(_maybeOfferBiometric());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tick?.cancel();
    super.dispose();
  }

  /// The pause left, counted down on screen until it ends.
  Future<void> _readPause() async {
    Duration left;
    try {
      left = await _lock.retryAfter();
    } catch (_) {
      return; // said when the PIN is submitted
    }
    if (!mounted) return;
    setState(() => _wait = left);
    _tick?.cancel();
    if (left > Duration.zero) {
      _tick = Timer(const Duration(seconds: 1), () => unawaited(_readPause()));
    }
  }

  Future<void> _maybeOfferBiometric() async {
    if (!AppState().appLockBiometricEnabled) return;
    final available = await _biometric.isAvailable();
    if (!mounted) return;
    setState(() => _biometricAvailable = available);
    if (available) unawaited(_tryBiometric());
  }

  Future<void> _tryBiometric() async {
    final ok = await _biometric.authenticate(
      reason: L10n.of(context).appLockBiometricReason,
    );
    if (!mounted || !ok) return;
    try {
      await _lock.resetAttempts();
    } catch (_) {}
    if (!mounted) return;
    widget.onUnlocked();
  }

  Future<void> _submit() async {
    if (_pin.length < 4) return;
    setState(() {
      _checking = true;
      _error = null;
    });
    bool ok;
    try {
      ok = await _lock.verifyPin(_pin);
    } catch (_) {
      // flutter_secure_storage's Linux backend can throw a PlatformException
      // (e.g. code 'KeyringLocked' if the Secret Service keyring is locked/
      // unavailable, or 'StorageError' if its stored data is corrupted —
      // see REQ-PLAT-007's keyring-corruption fault-injection test, which
      // reproduced both against the real plugin code) straight out of
      // read(). Left uncaught, this used to leave the screen stuck on a
      // disabled submit button forever with no visible error — not a crash,
      // not data loss (the PIN is a local convenience lock, not the Matrix
      // session), but a silent dead end. Treat it as "can't check right
      // now" and point at the existing "Forgot PIN?" recovery path.
      if (!mounted) return;
      setState(() {
        _checking = false;
        _error = L10n.of(context).appLockCheckPinError;
      });
      return;
    }
    if (!mounted) return;
    if (ok) {
      widget.onUnlocked();
      return;
    }
    setState(() {
      _checking = false;
      _error = L10n.of(context).appLockWrongPin;
      _pin = '';
    });
    await _readPause();
  }

  @override
  Widget build(BuildContext context) {
    if (_forgot) {
      return ForgotPinScreen(
        onRecovered: widget.onUnlocked,
        onCancel: () => setState(() => _forgot = false),
      );
    }
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                BCIcon(
                  BCIcons.lock,
                  size: 48,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(height: 12),
                Text(
                  L10n.of(context).appLockLockedTitle,
                  style: theme.textTheme.titleLarge,
                ),
                const SizedBox(height: 4),
                Text(
                  L10n.of(context).appLockEnterPinPrompt,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 24),
                if (_error != null) ...[
                  Text(
                    _error!,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                  const SizedBox(height: 12),
                ],
                if (_wait > Duration.zero) ...[
                  withSemanticsId(
                    AppLockIds.retryWait,
                    Text(
                      L10n.of(context).appLockRetryWait(
                        (_wait.inMilliseconds / 1000).ceil(),
                      ),
                      key: AppLockKeys.retryWait,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                PinPad(
                  length: _pin.length,
                  submitLabel: L10n.of(context).unlock,
                  onDigit: (d) => setState(() {
                    _error = null;
                    _pin += d;
                  }),
                  onBackspace: () => setState(() {
                    if (_pin.isNotEmpty)
                      _pin = _pin.substring(0, _pin.length - 1);
                  }),
                  onSubmit:
                      _pin.length >= 4 && !_checking && _wait == Duration.zero
                      ? _submit
                      : null,
                ),
                if (_biometricAvailable) ...[
                  const SizedBox(height: 12),
                  Tooltip(
                    message: L10n.of(context).appLockUnlockWithBiometrics,
                    child: IconButton.filledTonal(
                      onPressed: _tryBiometric,
                      icon: const BCIcon(BCIcons.fingerprint),
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                TextButton(
                  onPressed: () => setState(() => _forgot = true),
                  child: Text(L10n.of(context).appLockForgotPin),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Two-step PIN creation/change flow: enter, then confirm.
class PinSetupScreen extends StatefulWidget {
  /// Called with `true` once a PIN has been saved, `false` on cancel.
  final ValueChanged<bool> onDone;
  const PinSetupScreen({required this.onDone, super.key});

  @override
  State<PinSetupScreen> createState() => _PinSetupScreenState();
}

class _PinSetupScreenState extends State<PinSetupScreen> {
  final AppLockUseCase _lock = AppLockUseCase();
  String _first = '';
  String _entry = '';
  bool _confirming = false;
  String? _error;

  Future<void> _submit() async {
    if (_entry.length < 4) return;
    if (!_confirming) {
      setState(() {
        _first = _entry;
        _entry = '';
        _confirming = true;
      });
      return;
    }
    if (_entry != _first) {
      setState(() {
        _error = L10n.of(context).appLockPinsDontMatch;
        _first = '';
        _entry = '';
        _confirming = false;
      });
      return;
    }
    try {
      await _lock.setPin(_entry);
    } catch (_) {
      // Same secure-storage failure mode as AppLockScreen._submit() above
      // (see its comment) — a locked/corrupted keyring must produce a
      // visible error and let the user retry, not leave this screen hung
      // with onDone() never called.
      if (!mounted) return;
      setState(() {
        _error = L10n.of(context).appLockSavePinError;
        _first = '';
        _entry = '';
        _confirming = false;
      });
      return;
    }
    if (!mounted) return;
    widget.onDone(true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      appBar: AppBar(
        title: Semantics(
          header: true,
          child: Text(
            _confirming
                ? L10n.of(context).appLockConfirmPinTitle
                : L10n.of(context).appLockSetPinTitle,
          ),
        ),
        // REQ-PLAT-025: a bare icon-only close button with no Tooltip — a
        // VoiceOver user landing on it would hear only "button".
        leading: IconButton(
          icon: const BCIcon(BCIcons.x),
          tooltip: L10n.of(context).close,
          onPressed: () => widget.onDone(false),
        ),
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                BCIcon(
                  BCIcons.lock,
                  size: 40,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(height: 12),
                Text(
                  _confirming
                      ? L10n.of(context).appLockReenterPinPrompt
                      : L10n.of(context).appLockChoosePinPrompt,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 24),
                if (_error != null) ...[
                  Text(
                    _error!,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                  const SizedBox(height: 12),
                ],
                PinPad(
                  length: _entry.length,
                  submitLabel: _confirming
                      ? L10n.of(context).appLockConfirmButton
                      : L10n.of(context).continueText,
                  onDigit: (d) => setState(() {
                    _error = null;
                    _entry += d;
                  }),
                  onBackspace: () => setState(() {
                    if (_entry.isNotEmpty)
                      _entry = _entry.substring(0, _entry.length - 1);
                  }),
                  onSubmit: _entry.length >= 4 ? _submit : null,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// "Forgot PIN?" recovery (REQ-PLAT-018). There is no separate PIN-recovery
/// secret, so recovery means re-proving identity with the Matrix account
/// password — the same credential normal login uses — then setting a fresh
/// PIN. Never permanently locks the user out or requires reinstalling.
class ForgotPinScreen extends StatefulWidget {
  final VoidCallback onRecovered;
  final VoidCallback onCancel;
  const ForgotPinScreen({
    required this.onRecovered,
    required this.onCancel,
    super.key,
  });

  @override
  State<ForgotPinScreen> createState() => _ForgotPinScreenState();
}

class _ForgotPinScreenState extends State<ForgotPinScreen> {
  final _passwordCtrl = TextEditingController();
  bool _obscure = true;
  bool _loading = false;
  String? _error;
  bool _needsNewPin = false;

  /// Without a signed-in account there is no password to ask for.
  late final bool _noAccount = _readNoAccount();

  static bool _readNoAccount() {
    try {
      return !BareChatBackend.screen().isLoggedIn;
    } catch (_) {
      return false; // no core to ask: the password, as before
    }
  }

  @override
  void dispose() {
    _passwordCtrl.dispose();
    super.dispose();
  }

  Future<void> _reauthenticate() async {
    final backend = BareChatBackend.screen();
    final userId = backend.userId;
    final homeserver = backend.homeserver;
    final password = _passwordCtrl.text;
    if (userId == null || homeserver == null || password.isEmpty) {
      setState(() => _error = L10n.of(context).appLockEnterAccountPassword);
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // Re-authenticating with the account password is the recovery path:
      // no separate PIN-recovery secret exists, so proving the Matrix
      // password is what stands in for "you are still the account owner".
      await backend.login(homeserver, userId, password);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = L10n.of(context).appLockIncorrectPassword;
      });
      return;
    }
    await _dropPin();
  }

  Future<void> _confirmByDevice() async {
    final l10n = L10n.of(context);
    setState(() {
      _loading = true;
      _error = null;
    });
    final device = BiometricUseCase();
    final can = await device.canAuthenticateDevice();
    final ok =
        can &&
        await device.authenticateDevice(reason: l10n.appLockBiometricReason);
    if (!mounted) return;
    if (!ok) {
      setState(() {
        _loading = false;
        _error = l10n.appLockDeviceConfirmFailed;
      });
      return;
    }
    await _dropPin();
  }

  Future<void> _dropPin() async {
    // The owner is proven past this point — any failure from
    // here on is a local secure-storage problem (e.g. a locked/corrupted
    // keyring; see REQ-PLAT-007's fault-injection test), not a wrong
    // password, so it must say so rather than reusing the message above and
    // sending the user into a retry loop that can never succeed.
    try {
      await AppLockUseCase().clearPin();
      await AppState().setAppLockBiometricEnabled(false);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = L10n.of(context).appLockPinResetError;
      });
      return;
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      _needsNewPin = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_needsNewPin) {
      return PinSetupScreen(onDone: (_) => widget.onRecovered());
    }
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      appBar: AppBar(
        title: Semantics(
          header: true,
          child: Text(L10n.of(context).appLockForgotPinTitle),
        ),
        // REQ-PLAT-025: same bare-icon-close gap as PinSetupScreen above.
        leading: IconButton(
          icon: const BCIcon(BCIcons.x),
          tooltip: L10n.of(context).close,
          onPressed: widget.onCancel,
        ),
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    _noAccount
                        ? L10n.of(context).appLockDeviceConfirmDescription
                        : L10n.of(context).appLockForgotPinDescription,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 16),
                  if (_error != null) ...[
                    Text(
                      _error!,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (_noAccount)
                    withSemanticsId(
                      AppLockIds.deviceConfirm,
                      FilledButton(
                        key: AppLockKeys.deviceConfirm,
                        onPressed: _loading ? null : _confirmByDevice,
                        child: Text(L10n.of(context).appLockDeviceConfirm),
                      ),
                    )
                  else ...[
                    TextField(
                      controller: _passwordCtrl,
                      obscureText: _obscure,
                      autofocus: true,
                      enabled: !_loading,
                      decoration: InputDecoration(
                        labelText: L10n.of(context).appLockAccountPasswordLabel,
                        // REQ-PLAT-025: login.dart's own password-visibility
                        // toggle already carries `tooltip: 'Show/hide
                        // password'` — this identical control (same icons,
                        // same behavior, just a different screen) had none.
                        suffixIcon: IconButton(
                          icon: BCIcon(
                            _obscure
                                ? BCIcons.eye
                                : BCIcons.eyeOff,
                          ),
                          tooltip: L10n.of(context).showHidePassword,
                          onPressed: () => setState(() => _obscure = !_obscure),
                        ),
                      ),
                      onSubmitted: (_) {
                        if (!_loading) _reauthenticate();
                      },
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: _loading ? null : _reauthenticate,
                      child: _loading
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text(L10n.of(context).unlock),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
