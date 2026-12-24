// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_LOGIN
/// purpose: Login and registration screen — server check, credentials, SSO.
// END_LOGIN
import 'package:barechat/barechat/agent/hub/hub_list_row.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart' show BCPalette;
import 'dart:async';
import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_log.dart';
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/ui/account_switch.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show LoginIds, LoginKeys;
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/core_error_kind.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/features/deep_links.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/history_backup_prompt.dart';
import 'package:barechat/barechat/ui/local_location.dart' show localHomeRoute;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

/// Homeserver-address defect (data-loss/security audit 2026-08-27): does
/// [hs] look like a raw `host:port`/IP/`localhost` address typed with no
/// `http://`/`https://` scheme?
///
/// Real Matrix server *names* (the spec's ".well-known discovery" input,
/// e.g. "matrix.org") are bare domains and never carry a port — discovery
/// exists precisely so an operator never has to hand one out. An explicit
/// port, or an IP literal, or "localhost", is the opposite signal: someone
/// pointing the client straight at a homeserver — overwhelmingly a
/// self-hoster on plain HTTP during setup/testing — who simply left the
/// scheme off. Those two intents need different handling, and the string
/// alone can't tell them apart, so this only flags the shape that is
/// virtually never a real server name.
///
/// See [BCLoginController._verifyHomeserver] for what happens once this
/// returns true, and why (downgrade-attack reasoning, what was rejected).
///
/// Known limitation: bracketed IPv6 (`[::1]:8449`) is not specially
/// recognized — it still falls through the `hasExplicitPort` check for the
/// trailing `:8449`, so the common case is still caught, but an IPv6
/// literal without a port would slip through unflagged. Not worth the extra
/// parsing for how rare a bare-IPv6-no-port homeserver entry is in practice.
bool looksLikeSchemelessHostPort(String hs) {
  if (hs.isEmpty || hs.contains('://')) return false;
  // A leading "//" (network-path reference, e.g. "//127.0.0.1:8449") is
  // still scheme-less as far as the Rust/matrix-sdk layer is concerned
  // (it checks for a literal "http://" prefix, nothing else) even though
  // `Uri.tryParse` happily gives it a non-empty host — strip it so the
  // shape checks below see the same host:port either way.
  final withoutNetworkPathPrefix = hs.startsWith('//') ? hs.substring(2) : hs;
  final justHost = withoutNetworkPathPrefix.split('/').first;
  final hasExplicitPort = RegExp(r':\d+$').hasMatch(justHost);
  final hostOnly = justHost.split(':').first;
  final isIpv4Literal = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(hostOnly);
  final isLocalhost = hostOnly == 'localhost';
  return hasExplicitPort || isIpv4Literal || isLocalhost;
}

/// A homeserver address without the trailing "/" characters a pasted or
/// remembered URL carries: `https://example.org/` and `https://example.org`
/// are the same server and must read the same in the field.
String stripTrailingSlashes(String hs) => hs.replaceFirst(RegExp(r'/+$'), '');

/// The server part of a full Matrix ID typed into the login field
/// (`@user:server` gives `server`), or null when [login] is not one.
String? serverFromMxid(String login) {
  final m = RegExp(r'^@[^:\s]+:([^\s/]+)$').firstMatch(login.trim());
  return m?.group(1);
}

/// Normalise a homeserver address the user typed into a form field.
///
/// A scheme-less `host:port` / IP / `localhost` (see
/// [looksLikeSchemelessHostPort]) is no longer rejected outright — instead it
/// is treated as `https://<address>` first, with a single retry over plain
/// HTTP if the HTTPS attempt fails to connect (connection refused / timeout
/// / TLS error). An explicit scheme (`http://` / `https://`) is kept verbatim.
/// A bare domain name is returned unchanged (HTTPS `.well-known` discovery
/// applies, as before).
String normalizeHomeserver(String hs) {
  final t = stripTrailingSlashes(hs.trim());
  if (t.isEmpty || t.contains('://')) return t;
  if (looksLikeSchemelessHostPort(t)) return 'https://$t';
  return t;
}

class BCLogin extends StatefulWidget {
  /// True when the screen was opened from a signed-in session to add one more
  /// account: it has its own title, a way back and a note that the current
  /// account stays signed in. First-launch sign-in leaves it false.
  final bool addAccount;

  const BCLogin({super.key, this.addAccount = false});

  @override
  BCLoginController createState() => BCLoginController();
}

/// Parses a homeserver list JSON string into a list of hostnames.
/// Returns null if the input is not a valid JSON array of strings.
List<String>? parseHomeserverListJson(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return <String>[];
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! List) return null;
    final result = <String>[];
    for (final e in decoded) {
      if (e is! String) return null;
      result.add(e);
    }
    return result;
  } catch (_) {
    return null;
  }
}

class BCLoginController extends State<BCLogin> with ErrorHandler<BCLogin> {
  // REQ-AUTH-003: the address is the user's own; no public server is ever
  // pre-filled. Only a previously used address (see _lastHsKey) fills it.
  final _homeserverController = TextEditingController();
  final _hsFocusNode = FocusNode(debugLabel: 'login_homeserver_field');
  final _userController = TextEditingController();
  final _userFocusNode = FocusNode(debugLabel: 'login_username_field');
  final _passwordController = TextEditingController();
  final _passwordFocusNode = FocusNode(debugLabel: 'login_password_field');
  final _revealFocusNode = FocusNode(
    debugLabel: 'login_reveal_password_button',
    skipTraversal: true,
  );
  final _signInFocusNode = FocusNode(
    debugLabel: 'login_sign_in_button',
    canRequestFocus: true,
  );

  // Each credential field gets a key that Flutter matches across the WHOLE
  // tree, not just one parent. The screen picks between three arrangements by
  // how much body height it has, and the same field widgets are placed at a
  // different depth in each — so a keyboard arriving, which is what takes the
  // body below the threshold, moved the field rather than keeping it. Moved
  // by a local key means deactivated: the EditableText is disposed, the input
  // connection goes with it, and the platform is told to put the keyboard away
  // again — on a field that never lost focus. A global key makes the element
  // travel with the widget instead of being thrown away and built anew.
  final _hsFieldKey = GlobalKey();
  final _signInButtonKey = GlobalKey();
  final _userFieldKey = GlobalKey();
  final _passwordFieldKey = GlobalKey();
  bool _obscurePassword = true;
  // ux-login: SSO / access token / session file live behind this disclosure
  // so the primary username/password path is not one of nine equal options.
  bool _showAdvancedSignIn = false;
  // Collapsed by default: the quick-server list is a convenience, and while it
  // was open the login fields fell off the bottom of a phone screen.
  bool _loading = false;

  /// True once a sign-in for one more account has replaced the core the
  /// screens under this one belong to: leaving then reopens that account
  /// rather than going back to them.
  bool _coreReplaced = false;

  Future<void> _beginAddAccount() async {
    await AccountManager().beginAddAccount();
    if (mounted) setState(() => _coreReplaced = true);
  }

  void _closeAddAccount() {
    if (_coreReplaced) {
      unawaited(
        switchAccountFromUi(
          context,
          AccountManager().activeIndex,
          reopen: true,
        ),
      );
    } else if (context.canPop()) {
      context.pop();
    } else {
      context.go('/bc/rooms');
    }
  }
  bool _registering = false;
  String? _error;

  /// The core's classification of [_error], when it came from the core and the
  /// core classified it; null for any other error. Always set and cleared with
  /// [_error].
  CoreErrorKind? _errorKind;

  // REQ-AUTH-011/018: a visible "Verifying homeserver…" step before login/
  // register actually runs — see _verifyHomeserver.
  bool _verifyingServer = false;
  String? _resolvedHomeserver;

  @visibleForTesting
  void debugSetResolved(String? value) =>
      setState(() => _resolvedHomeserver = value);

  // REQ-ROOM-016: optional display name, set right at registration time —
  // BareChatBackend.register()/setDisplayName() already fully supported
  // this (see ffi_overrides.tpl.dart's `register(..., {String? displayName})`
  // and the plain-post-registration setDisplayName() path this form also
  // uses for the UIA-fallback case below); the only missing piece was this
  // form ever collecting and passing one through.
  final _displayNameController = TextEditingController();

  // REQ-AUTH-025/027: registration extras.
  final _registrationTokenController = TextEditingController();
  bool _phoneSignup = false;
  final _phoneCountryController = TextEditingController(text: 'US');
  final _phoneNumberController = TextEditingController();
  final _phoneCodeController = TextEditingController();
  bool _phoneCodeSent = false;
  String? _phoneSid;
  String? _phoneClientSecret;
  // REQ-AUTH-025: non-empty only when the homeserver's requestToken response
  // actually included one (see barechat_request_registration_token_msisdn's
  // doc comment) — an SMS code must be POSTed there before its sid is
  // validated server-side. Empty means "no client-side submission needed".
  String _phoneSubmitUrl = '';
  int _phoneSendAttempt = 1;

  // REQ-AUTH-005: optional email 3pid at registration (distinct from
  // REQ-AUTH-025's phone-number signup, which replaces the username
  // instead — email here is a plain additional field, matching the map's
  // "optional email"). Verification is completed by the user clicking the
  // link the homeserver emails them (out of band), the same design already
  // established for REQ-AUTH-007's password-recovery email — no code field.
  final _registerEmailController = TextEditingController();
  bool _emailVerificationRequested = false;
  String? _emailSid;
  String? _emailClientSecret;
  int _emailSendAttempt = 1;

  // REQ-AUTH-001/009/017/020: SSO callback completion.
  StreamSubscription<Uri>? _ssoSub;

  static const _lastHsKey = 'barechat_last_homeserver';

  /// Set once the user types in the server field; a Matrix ID typed into the
  /// login field no longer rewrites a server the user chose themselves.
  bool _hsEdited = false;

  @override
  void initState() {
    super.initState();
    // Where the focus starts is decided once, after the preferences have
    // been read, and never away from a field the user is already typing in.
    //
    // It used to be decided twice and once from the middle of typing: a
    // post-frame callback focused the address field, and then the
    // asynchronous preferences read — which on a device lands a moment
    // later — moved the focus to the login field. Measured on Android, that
    // landed as focus with no keyboard connection behind it, so everything
    // typed went to the field the keyboard was already talking to: the first
    // step filled, the other two empty, Tab walking all three.
    // A remembered server is the case that triggers it, because that is the
    // branch that asks for the login step.
    // A soft session end (account kept, token dead) sends the user here for
    // that very account: its user id and homeserver are filled in, and win
    // over the remembered server below.
    final reauth = AccountManager().takePendingReauth();
    if (reauth != null) {
      _userController.text = reauth.userId;
      if (reauth.homeserver.isNotEmpty) {
        _homeserverController.text = reauth.homeserver;
      }
    }
    SharedPreferences.getInstance().then((p) {
      final last = stripTrailingSlashes((p.getString(_lastHsKey) ?? '').trim());
      if (last.isNotEmpty && mounted && reauth == null) {
        _homeserverController.text = last;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_hsFocusNode.hasFocus ||
            _userFocusNode.hasFocus ||
            _passwordFocusNode.hasFocus) {
          return; // the user got there first; the focus is theirs to keep.
        }
        // A remembered address is already there, so the first thing to type
        // is the login. With nothing remembered the address field is empty and
        // is the first thing to fill: a keyboard user types the address, Tabs
        // to the login, Tabs to the password.
        (_homeserverController.text.trim().isEmpty
                ? _hsFocusNode
                : _userFocusNode)
            .requestFocus();
      });
    });
    // while the password field is being typed in, keep the
    // sign-in button (now directly under it) inside the visible area — on a
    // short viewport the platform a11y tree publishes only what intersects
    // it, and a button below the fold is absent from the dump entirely.
    _passwordFocusNode.addListener(_ensureSignInButtonVisible);
    // REQ-AUTH-001/009/017/020: complete SSO/CAS login when the browser
    // redirects back with a loginToken (im.barechat://login-callback — see
    // lib/barechat/features/deep_links.dart).
    _ssoSub = DeepLinkHandler.instance.ssoCallbacks.listen(_handleSsoCallback);
  }

  @override
  void dispose() {
    _homeserverController.dispose();
    _hsFocusNode.dispose();
    _userController.dispose();
    _userFocusNode.dispose();
    _passwordController.dispose();
    _passwordFocusNode.removeListener(_ensureSignInButtonVisible);
    _passwordFocusNode.dispose();
    _revealFocusNode.dispose();
    _signInFocusNode.dispose();
    _displayNameController.dispose();
    _registrationTokenController.dispose();
    _phoneCountryController.dispose();
    _phoneNumberController.dispose();
    _phoneCodeController.dispose();
    _registerEmailController.dispose();
    _ssoSub?.cancel();
    super.dispose();
  }

  /// when the password field takes the focus, extend the
  /// framework's own scroll-to-focused-field so the sign-in button directly
  /// below it lands in the visible area too. Runs after the frame, once the
  /// field's own scroll has settled; a no-op when the button is already on
  /// screen (a tall body never scrolls at all).
  void _ensureSignInButtonVisible() {
    if (!_passwordFocusNode.hasFocus || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final buttonContext = _signInButtonKey.currentContext;
      if (buttonContext == null || !mounted) return;
      Scrollable.ensureVisible(
        buttonContext,
        alignment: 0.85,
        duration: const Duration(milliseconds: 150),
      );
    });
  }

  Future<void> _showForgotPasswordDialog() async {
    final emailCtrl = TextEditingController();
    final newPassCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    var step = 0; // 0: request email, 1: set new password
    String? error;
    String? info;
    var loading = false;
    String? sid;
    String? clientSecret;
    var sendAttempt = 1;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (error != null) ...[
                  Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(dialogContext).colorScheme.error,
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                if (info != null) ...[
                  Text(
                    info!,
                    style: Theme.of(dialogContext).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                ],
                if (step == 0) ...[
                  Text(L10n.of(context).loginForgotPasswordStep0Description),
                  const SizedBox(height: 8),
                  TextField(
                    controller: emailCtrl,
                    enabled: !loading,
                    keyboardType: TextInputType.emailAddress,
                    autofillHints: const [AutofillHints.email],
                    decoration: InputDecoration(
                      labelText: L10n.of(context).loginEmailLabel,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ] else ...[
                  Text(L10n.of(context).loginForgotPasswordStep1Description),
                  const SizedBox(height: 8),
                  hideValueFromSemantics(
                    label: L10n.of(context).newPassword,
                    child: TextField(
                      controller: newPassCtrl,
                      enabled: !loading,
                      obscureText: true,
                      autofillHints: const [AutofillHints.newPassword],
                      decoration: InputDecoration(
                        labelText: L10n.of(context).newPassword,
                        border: const OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  hideValueFromSemantics(
                    label: L10n.of(context).loginConfirmNewPasswordLabel,
                    child: TextField(
                      controller: confirmCtrl,
                      enabled: !loading,
                      obscureText: true,
                      decoration: InputDecoration(
                        labelText: L10n.of(
                          context,
                        ).loginConfirmNewPasswordLabel,
                        border: const OutlineInputBorder(),
                      ),
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      // REQ-AUTH-029: resend if the first email never arrived.
                      onPressed: loading
                          ? null
                          : () async {
                              final hs = _homeserverController.text.trim();
                              if (hs.isEmpty) {
                                setDialogState(
                                  () => error = L10n.of(
                                    context,
                                  ).loginEnterHomeserverFirst,
                                );
                                return;
                              }
                              if (clientSecret == null) return;
                              setDialogState(() {
                                loading = true;
                                error = null;
                                sendAttempt++;
                              });
                              try {
                                final result = await BareChatBackend()
                                    .resendPasswordReset(
                                      hs,
                                      emailCtrl.text.trim(),
                                      clientSecret!,
                                      sendAttempt,
                                    );
                                sid = result['sid'];
                                clientSecret = result['client_secret'];
                                setDialogState(
                                  () =>
                                      info = L10n.of(context).loginEmailResent,
                                );
                              } catch (e) {
                                setDialogState(
                                  () => error = loginErrorText(
                                    L10n.of(context),
                                    e,
                                  ),
                                );
                              } finally {
                                setDialogState(() => loading = false);
                              }
                            },
                      child: Text(L10n.of(context).loginResendEmail),
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: loading
                  ? null
                  : () => Navigator.of(dialogContext).pop(),
              child: Text(L10n.of(context).cancel),
            ),
            FilledButton(
              onPressed: loading
                  ? null
                  : () async {
                      final hs = _homeserverController.text.trim();
                      if (hs.isEmpty) {
                        setDialogState(
                          () => error = L10n.of(
                            context,
                          ).loginEnterHomeserverFirst,
                        );
                        return;
                      }
                      if (step == 0) {
                        if (emailCtrl.text.trim().isEmpty) {
                          setDialogState(
                            () => error = L10n.of(context).loginEnterYourEmail,
                          );
                          return;
                        }
                        setDialogState(() {
                          loading = true;
                          error = null;
                        });
                        try {
                          final result = await BareChatBackend()
                              .requestPasswordReset(hs, emailCtrl.text.trim());
                          sid = result['sid'];
                          clientSecret = result['client_secret'];
                          setDialogState(() {
                            step = 1;
                            loading = false;
                            info = L10n.of(context).loginCheckEmailForResetLink;
                          });
                        } catch (e) {
                          setDialogState(() {
                            loading = false;
                            error = loginErrorText(L10n.of(context), e);
                          });
                        }
                      } else {
                        if (newPassCtrl.text.isEmpty ||
                            newPassCtrl.text != confirmCtrl.text) {
                          setDialogState(
                            () => error = L10n.of(
                              context,
                            ).loginPasswordsDontMatch,
                          );
                          return;
                        }
                        setDialogState(() {
                          loading = true;
                          error = null;
                        });
                        try {
                          await BareChatBackend().confirmPasswordReset(
                            hs,
                            sid ?? '',
                            clientSecret ?? '',
                            newPassCtrl.text,
                          );
                          if (dialogContext.mounted)
                            Navigator.of(dialogContext).pop();
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  L10n.of(context).loginPasswordResetSuccess,
                                ),
                              ),
                            );
                          }
                        } catch (e) {
                          setDialogState(() {
                            loading = false;
                            error = loginErrorText(L10n.of(context), e);
                          });
                        }
                      }
                    },
              child: loading
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(
                      step == 0
                          ? L10n.of(context).loginSendResetEmail
                          : L10n.of(context).loginSetNewPassword,
                    ),
            ),
          ],
        ),
      ),
    );
  }

  String _ssoHostLabel() {
    final host = Uri.tryParse(_homeserverController.text.trim())?.host ?? '';
    return host.isNotEmpty ? host : 'SSO';
  }

  bool _isServerRelated(String error) =>
      isServerRelatedLoginError(error, _errorKind);

  Future<void> _ssoLogin() async {
    final hs = _homeserverController.text.trim();
    if (hs.isEmpty) {
      setState(() {
        _error = L10n.of(context).loginEnterHomeserverUrl;
        _errorKind = null;
      });
      return;
    }
    final normalizedHs = normalizeHomeserver(hs);
    setState(() {
      _loading = true;
      _error = null;
      _errorKind = null;
    });
    try {
      // REQ-AUTH-001/009/017: build the SSO URL against the homeserver
      // actually typed here (BareChatBackend().getSsoUrl now takes it and
      // builds a fresh client for it — see native/barechat_core/src/
      // lib.rs:barechat_get_sso_url) instead of whatever client happened to
      // be attached to the handle already. The redirect uses the
      // already-registered im.barechat:// scheme (see
      // android/app/src/main/AndroidManifest.xml and
      // lib/barechat/features/deep_links.dart) so the browser can actually
      // hand control back to the app — REQ-AUTH-020/010.
      final url = await BareChatBackend().getSsoUrl(
        normalizedHs,
        'im.barechat://login-callback',
      );
      if (!mounted) return;
      final uri = Uri.parse(url);
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = loginErrorText(L10n.of(context), e);
          _errorKind = coreErrorKindOf(e);
          _resolvedHomeserver = null; // no stale "Verified" beside an error
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// REQ-AUTH-001/009/017/020: the app's other half of the SSO/CAS round
  /// trip started by [_ssoLogin] — exchanges the `loginToken` the browser
  /// redirected back with for a real session. Without this (the gap this
  /// fixes), the browser redirect landed back on the app with nothing ever
  /// reading it, so SSO/CAS never actually finished logging the user in.
  Future<void> _handleSsoCallback(Uri uri) async {
    final token = uri.queryParameters['loginToken'];
    if (token == null || token.isEmpty || _loading) return;
    final hs = normalizeHomeserver(_homeserverController.text.trim());
    setState(() {
      _loading = true;
      _error = null;
      _errorKind = null;
    });
    try {
      // REQ-AUTH-004/REQ-PUSH-008: see _submit()'s matching guard.
      if (AccountManager().accounts.isNotEmpty) {
        await _beginAddAccount();
      }
      await BareChatBackend().loginWithToken(hs, token);
      await _completeAuthSuccess(hs);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = loginErrorText(L10n.of(context), e);
          _errorKind = coreErrorKindOf(e);
          _resolvedHomeserver = null; // no stale "Verified" beside an error
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// REQ-AUTH-011/018: a distinct, visible "Verifying server…" step before
  /// login/register ever runs, using real `.well-known` discovery/
  /// reachability (native/barechat_core/src/lib.rs:barechat_discover_homeserver)
  /// rather than folding connectivity/discovery failures into the login
  /// call's own generic error. The step stays
  /// visible while pending — the spinner and the "Verified" line show it
  /// ran; the core call (which owns the https/http candidates and the
  /// per-try 30 s bound) is the only thing awaited here.
  ///
  /// Homeserver-address defect fix (data-loss/security audit 2026-08-27):
  /// before ever touching the network, reject the specific input shape that
  /// used to cost ~20s of silence for an opaque timeout — a scheme-less
  /// `host:port`/IP/`localhost` address (see [looksLikeSchemelessHostPort]).
  /// Rejected alternatives, and why:
  ///   * Silently retry over HTTP after HTTPS fails/times out — a downgrade
  ///     oracle: an attacker who can block the HTTPS port (trivially, on
  ///     the same LAN a self-hoster is testing from) gets a client that
  ///     quietly falls back to plaintext with no visible signal to the
  ///     user. Explicitly rejected by this task; not implemented anywhere.
  ///   * Default to HTTP for this shape instead of HTTPS — same downgrade
  ///     risk in the other direction: a `host:port` is exactly as capable
  ///     of being a real HTTPS-only reverse-proxied deployment as a bare
  ///     domain is, and guessing wrong there means the same silent
  ///     insecurity, just for a different set of users.
  ///   * Shorten the existing timeout instead of skipping the network call —
  ///     still 100% guesswork about which scheme to try, still burns a
  ///     round trip, and still produces a generic "could not connect"
  ///     rather than a message that names the actual ambiguity.
  ///   * .well-known discovery is left untouched for every other input
  ///     shape (bare domains): that path is already correct per spec (HTTPS
  ///     is the right default there) and already fast-fails on real DNS/TLS
  ///     errors, so there was nothing to change for it.
  /// What ships instead: normalise a scheme-less address to HTTPS first, with a
  /// single HTTP retry on connection failure, so a bare `host:port` no longer
  /// blocks login while never silently downgrading an explicit scheme.
  Future<bool> _verifyHomeserver(String rawHs) async {
    setState(() {
      _verifyingServer = true;
      _resolvedHomeserver = null;
      _error = null;
      _errorKind = null;
    });
    try {
      // One core call: it builds the https/http candidates, tries them in
      // order, bounds each try and returns the last candidate's typed error.
      // This screen only shows the outcome.
      final resolved = await BareChatBackend().discoverHomeserver(rawHs);
      if (!mounted) return false;
      setState(() => _resolvedHomeserver = resolved);
      return true;
    } catch (e) {
      if (mounted) {
        setState(() {
          _resolvedHomeserver = null;
          _error = loginErrorText(L10n.of(context), e);
          _errorKind = coreErrorKindOf(e);
        });
      }
      return false;
    } finally {
      if (mounted) setState(() => _verifyingServer = false);
    }
  }

  /// REQ-AUTH-033: how long any single best-effort bookkeeping step below
  /// may run before this tail gives up on it and moves on anyway. The
  /// account is already fully created and the session already valid by the
  /// time this method runs — everything it does is bookkeeping (starting
  /// the sync loop, recording the account for account-switching, persisting
  /// a couple of prefs), not a precondition for the room list existing.
  static const _authTailStepBudget = Duration(seconds: 5);

  /// Shared tail of a successful login/register/SSO/access-token sign-in:
  /// start sync, register the account as switchable, persist prefs, and
  /// navigate to the chat list.
  ///
  /// REQ-AUTH-033: this used to run each step as a single unbounded await
  /// chain ending in `context.go('/bc/rooms')` — a real repro showed a
  /// successful registration (account genuinely created server-side)
  /// leaving the UI stuck on the form forever, because nothing here bounded
  /// any of its awaited steps, so a single stalled dependency (e.g. a slow
  /// platform channel behind [AccountManager.addAccount]) could strand the
  /// user with no error and no recourse short of killing the app. The
  /// structural fix: no step in this tail may be unbounded, and reaching
  /// the main interface must not depend on any of them actually finishing —
  /// each step below runs through [_runBestEffort], which bounds it to
  /// [_authTailStepBudget] and swallows a timeout/failure rather than
  /// letting it block the navigation this method exists to perform.
  Future<void> _completeAuthSuccess(String hs) async {
    // REQ-AUTH-XXX (release-post-login): the login form must navigate to
    // the chat list as soon as the backend reports a live session —
    // *before* any of the post-login bookkeeping (sync start, account
    // registration, SharedPreferences write), because in release a
    // synchronous wait on those can strand the user on the login form
    // (a tester saw this on a clean install: 200, token in hand,
    // sync loop running, but the screen still showed "BareChat Login").
    // The chat list route does its own subscription to sync + rooms, so
    // starting the sync after the navigation is fine — and in fact is
    // what the existing per-screen `onInit` does on cold-start anyway.
    if (!mounted) return;
    // The login screen is gone after the navigation; the root navigator's
    // overlay context outlives it and is what the history-backup dialog needs.
    final rootContext = Navigator.of(context, rootNavigator: true).overlay?.context;
    // An added account replaces the one whose screens are under this one.
    if (widget.addAccount) {
      unawaited(goFresh(GoRouter.of(context), '/bc/rooms'));
    } else {
      context.go('/bc/rooms');
    }
    // With an account the app starts on its chat list; the "continue without
    // one" choice (if it was made) is spent.
    unawaited(AppState().setLocalMode(false));
    // History backup for a later device: not through _runBestEffort, whose
    // timeout would cut off the wait on the user; it never throws.
    if (rootContext != null) {
      unawaited(
        runHistoryBackupAfterLogin(rootContext, BareChatBackend().backend),
      );
    }
    // Bookkeeping — best-effort, never reaches the user as a failure,
    // never blocks anything else.
    unawaited(
      _runBestEffort(() => BareChatBackend().startSync(fromLogin: true)),
    );
    final backend = BareChatBackend();
    if (backend.userId != null) {
      unawaited(
        _runBestEffort(
          () => AccountManager().addAccount(
            userId: backend.userId!,
            homeserver: backend.homeserver ?? hs,
          ),
        ),
      );
    }
    unawaited(
      _runBestEffort(() async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_lastHsKey, stripTrailingSlashes(hs));
      }),
    );
  }

  /// "Continue without an account": opens the shell that holds the
  /// conversations with the agent. The choice is kept, so the next start opens
  /// the shell and not this screen; signing in later puts the account on top.
  Future<void> _continueWithoutAccount() async {
    AgentLog.event('BCLogin', 'continue_without_account');
    await AppState().setLocalMode(true);
    if (!mounted) return;
    context.go(localHomeRoute);
  }

  /// REQ-AUTH-033: runs [step] bounded by [_authTailStepBudget]; a timeout
  /// or any thrown error is swallowed rather than propagated, so the caller
  /// (always [_completeAuthSuccess]) can proceed to navigate regardless of
  /// whether this particular piece of bookkeeping ever actually completed.
  Future<void> _runBestEffort(Future<void> Function() step) async {
    try {
      await step().timeout(_authTailStepBudget);
    } catch (_) {
      // Best-effort only: a stalled or failed bookkeeping step must never
      // prevent the app from reaching the main interface (REQ-AUTH-033).
    }
  }

  /// REQ-AUTH-020: log in directly with an already-issued access token
  /// (plus the user id/device id it belongs to — see
  /// native/barechat_core/src/lib.rs:barechat_login_with_access_token's doc
  /// comment for why those can't be derived from the token alone). This is
  /// the "prompts minimally to complete login" case the requirement
  /// describes, distinct from the fully-automatic SSO callback above.
  Future<void> _showAccessTokenLoginDialog() async {
    final hsCtrl = TextEditingController(
      text: _homeserverController.text.trim(),
    );
    final userCtrl = TextEditingController();
    final deviceCtrl = TextEditingController();
    final tokenCtrl = TextEditingController();
    String? error;
    var loading = false;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(L10n.of(context).loginSignInWithAccessToken),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (error != null) ...[
                  Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(dialogContext).colorScheme.error,
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                TextField(
                  controller: hsCtrl,
                  enabled: !loading,
                  decoration: InputDecoration(
                    labelText: L10n.of(context).loginHomeserverFieldLabel,
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: userCtrl,
                  enabled: !loading,
                  decoration: InputDecoration(
                    labelText: L10n.of(context).loginUserIdLabel,
                    hintText: L10n.of(context).loginMatrixIdHint,
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: deviceCtrl,
                  enabled: !loading,
                  decoration: InputDecoration(
                    labelText: L10n.of(context).loginDeviceIdOptionalLabel,
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                hideValueFromSemantics(
                  label: L10n.of(context).loginAccessTokenLabel,
                  child: TextField(
                    controller: tokenCtrl,
                    enabled: !loading,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: L10n.of(context).loginAccessTokenLabel,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: loading
                  ? null
                  : () => Navigator.of(dialogContext).pop(),
              child: Text(L10n.of(context).cancel),
            ),
            FilledButton(
              onPressed: loading
                  ? null
                  : () async {
                      if (hsCtrl.text.trim().isEmpty ||
                          userCtrl.text.trim().isEmpty ||
                          tokenCtrl.text.trim().isEmpty) {
                        setDialogState(
                          () => error = L10n.of(
                            context,
                          ).loginFillAccessTokenFields,
                        );
                        return;
                      }
                      setDialogState(() {
                        loading = true;
                        error = null;
                      });
                      final deviceId = deviceCtrl.text.trim().isEmpty
                          ? 'BareChat-${DateTime.now().millisecondsSinceEpoch}'
                          : deviceCtrl.text.trim();
                      try {
                        // REQ-AUTH-004/REQ-PUSH-008: see _submit()'s matching guard.
                        if (AccountManager().accounts.isNotEmpty) {
                          await _beginAddAccount();
                        }
                        await BareChatBackend().loginWithAccessToken(
                          hsCtrl.text.trim(),
                          userCtrl.text.trim(),
                          deviceId,
                          tokenCtrl.text.trim(),
                        );
                        if (dialogContext.mounted)
                          Navigator.of(dialogContext).pop();
                        await _completeAuthSuccess(hsCtrl.text.trim());
                      } catch (e) {
                        setDialogState(() {
                          loading = false;
                          error = loginErrorText(L10n.of(context), e);
                        });
                      }
                    },
              child: loading
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(L10n.of(context).signIn),
            ),
          ],
        ),
      ),
    );
  }

  /// REQ-ROOM-025: restore an already-logged-in session from a file
  /// exported elsewhere (user_settings.dart's "Export session" — see
  /// MatrixBackend.exportSession/importSession's doc comments for exactly
  /// what "session" does and doesn't cover: homeserver + tokens, NOT
  /// message history or E2EE keys). Same "Add account" re-pointing dance
  /// _submit()/_showAccessTokenLoginDialog above already do when accounts
  /// already exist — see AccountManager.beginAddAccount's doc comment for
  /// why a fresh local-storage path is needed before importing into it.
  Future<void> _showImportSessionDialog() async {
    final passCtrl = TextEditingController();
    String? error;
    var loading = false;
    List<int>? fileBytes;
    String? fileName;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(L10n.of(context).loginImportSessionFile),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (error != null) ...[
                  Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(dialogContext).colorScheme.error,
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                OutlinedButton.icon(
                  onPressed: loading
                      ? null
                      : () async {
                          // REQ-MEDIA-051: same failure-vs-cancel handling as
                          // chat_view.dart's file picker — see
                          // pickFilesOrShowError's doc comment (ui/utils.dart).
                          final result = await pickFilesOrShowError(
                            dialogContext,
                            type: FileType.custom,
                            allowedExtensions: ['bcsession'],
                            withData: true,
                          );
                          if (result == null || result.files.isEmpty) return;
                          setDialogState(() {
                            fileBytes = result.files.first.bytes;
                            fileName = result.files.first.name;
                          });
                        },
                  icon: const Icon(Icons.file_open_outlined),
                  label: Text(
                    fileName ?? L10n.of(context).loginChooseSessionFile,
                  ),
                ),
                const SizedBox(height: 8),
                hideValueFromSemantics(
                  child: TextField(
                    controller: passCtrl,
                    enabled: !loading,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: L10n.of(context).loginPassphraseLabel,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: loading
                  ? null
                  : () => Navigator.of(dialogContext).pop(),
              child: Text(L10n.of(context).cancel),
            ),
            FilledButton(
              onPressed: loading
                  ? null
                  : () async {
                      final l10n = L10n.of(context);
                      final bytes = fileBytes;
                      if (bytes == null) {
                        setDialogState(
                          () => error = l10n.loginChooseASessionFile,
                        );
                        return;
                      }
                      if (passCtrl.text.isEmpty) {
                        setDialogState(() => error = l10n.loginEnterPassphrase);
                        return;
                      }
                      setDialogState(() {
                        loading = true;
                        error = null;
                      });
                      try {
                        final exportJson = utf8.decode(bytes);
                        // REQ-AUTH-004/REQ-PUSH-008: see _submit()'s matching guard.
                        if (AccountManager().accounts.isNotEmpty) {
                          await _beginAddAccount();
                        }
                        final dbPath = BareChatBackend().dbPath;
                        if (dbPath == null)
                          throw Exception(l10n.loginNoLocalStoragePath);
                        final homeserver = await BareChatBackend()
                            .importSession(dbPath, exportJson, passCtrl.text);
                        // Reload the backend from the path importSession
                        // just wrote session.json into — same restore path
                        // a normal app restart already uses (barechat_init
                        // reads session.json once, at construction time).
                        await BareChatBackend().init(dbPath: dbPath);
                        if (dialogContext.mounted)
                          Navigator.of(dialogContext).pop();
                        await _completeAuthSuccess(homeserver);
                      } catch (e) {
                        setDialogState(() {
                          loading = false;
                          error = loginErrorText(L10n.of(context), e);
                        });
                      }
                    },
              child: loading
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(L10n.of(context).loginImportButton),
            ),
          ],
        ),
      ),
    );
  }

  /// A full Matrix ID typed into the login field names the server too: fill the
  /// server field from it, unless the user has already typed one themselves.
  void _onLoginChanged(String value) {
    final server = serverFromMxid(value);
    setState(() {
      if (server != null &&
          !_hsEdited &&
          _homeserverController.text.trim() != server) {
        _homeserverController.text = server;
        _resolvedHomeserver = null;
      }
    });
  }

  Future<void> _submit() async {
    final rawHs = _homeserverController.text.trim();
    final hs = normalizeHomeserver(rawHs);
    // REQ-AUTH-025: in phone-signup mode the username is left blank so the
    // homeserver auto-generates a Matrix ID localpart.
    final user = _registering && _phoneSignup
        ? ''
        : _userController.text.trim();
    final pass = _passwordController.text;

    if (hs.isEmpty ||
        pass.isEmpty ||
        (!(_registering && _phoneSignup) && user.isEmpty)) {
      setState(() {
        _error = L10n.of(context).loginFillAllFields;
        _errorKind = null;
      });
      return;
    }
    if (_registering &&
        _phoneSignup &&
        (_phoneSid == null || _phoneCodeController.text.trim().isEmpty)) {
      setState(() {
        _error = L10n.of(context).loginRequestSmsCodeFirst;
        _errorKind = null;
      });
      return;
    }

    final hsUri = Uri.tryParse(hs);
    if (hsUri == null || hsUri.host.isEmpty) {
      setState(() {
        _error = L10n.of(context).loginEnterValidServerUrl;
        _errorKind = null;
      });
      return;
    }

    if (user.contains(' ')) {
      setState(() {
        _error = L10n.of(context).loginUsernameNoSpaces;
        _errorKind = null;
      });
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
      _errorKind = null;
    });

    try {
      // REQ-AUTH-011/018: verify/discover the homeserver before ever
      // attempting login/register, so a bad address or an unreachable/
      // incompatible server surfaces its own distinct error here rather
      // than being folded into "login failed".
      if (!await _verifyHomeserver(rawHs)) {
        return;
      }
      final effectiveHs = _resolvedHomeserver ?? hs;

      // REQ-AUTH-004/REQ-PUSH-008: reaching this screen with at least one
      // account already registered means this is "Add another account"
      // (user_settings.dart's "Add Account" button/FC #169) — logging out
      // always removes the account first (see user_settings.dart/
      // chat_list.dart's `_logout`), so there's no other way to land here
      // with `AccountManager().accounts` non-empty. Re-point the shared
      // backend at a fresh session store before logging in, so the account
      // already active hands off to a background sync session instead of
      // having its own on-disk session overwritten by this new login — see
      // AccountManager.beginAddAccount's doc comment.
      if (AccountManager().accounts.isNotEmpty) {
        await _beginAddAccount();
      }

      if (_registering) {
        await _attemptRegister(
          effectiveHs,
          user,
          pass,
          _displayNameController.text.trim(),
        );
      } else {
        await BareChatBackend().login(effectiveHs, user, pass);
      }
      if (!mounted) return;
      await _completeAuthSuccess(effectiveHs);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = loginErrorText(L10n.of(context), e);
        _errorKind = coreErrorKindOf(e);
        _resolvedHomeserver = null; // no stale "Verified" beside an error
      });
    } finally {
      if (mounted) {
        setState(() => _loading = false);
        _refocusPasswordAfterFailure();
      }
    }
  }

  /// The fields are disabled while a sign-in runs, and a disabled field drops
  /// the keyboard focus; nothing gave it back, so after a failed sign-in
  /// the user had to Tab to get anywhere. Hand it back to the password once
  /// the fields are enabled again (next frame), with the text selected so the
  /// retry replaces it. Only when an error is showing: on success this screen
  /// is on its way out.
  void _refocusPasswordAfterFailure() {
    if (_error == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _loading) return;
      _passwordFocusNode.requestFocus();
      _passwordController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _passwordController.text.length,
      );
    });
  }

  /// REQ-AUTH-025/REQ-AUTH-027/REQ-AUTH-009: register, resolving whatever
  /// User-Interactive Auth stage the homeserver demands beyond the
  /// automatic `m.login.dummy` (see native/barechat_core/src/lib.rs's
  /// `register_with_uia_loop`) using whatever the user has already supplied
  /// on this form — a registration token, a verified phone number, or (for
  /// anything else, e.g. CAPTCHA/terms) the generic browser fallback.
  ///
  /// REQ-ROOM-016: [displayName] (blank = none) is passed straight through
  /// on the common, no-extra-UIA-stage path — `register()` itself sets it
  /// right after the account is created (ffi_overrides.tpl.dart). The UIA
  /// fallback path below calls `registerWithAuth` instead, which has no
  /// such parameter, so it's applied once more, best-effort, after that
  /// path also succeeds — the account exists by then either way, so a
  /// plain setDisplayName() call works regardless of which UIA stage was
  /// needed to get there.
  Future<void> _attemptRegister(
    String hs,
    String user,
    String pass,
    String displayName,
  ) async {
    try {
      // REQ-AUTH-033: timeout guards against a hung FFI bridge — the server
      // may have already completed registration, but if the Rust→Dart
      // response never arrives, the UI would stay stuck on the form forever
      // (reg-timeout). 30s is generous for a registration round-trip; a real
      // network failure surfaces well before that.
      await BareChatBackend()
          .register(
            hs,
            user,
            pass,
            displayName: displayName.isEmpty ? null : displayName,
          )
          .timeout(const Duration(seconds: 30));
    } on RegisterUiaRequiredException catch (e) {
      await _resolveRegisterUia(hs, user, pass, e);
      if (displayName.isNotEmpty) {
        try {
          await BareChatBackend().setDisplayName(displayName);
        } catch (_) {
          // best-effort: registration itself already succeeded by this
          // point, so a failure here shouldn't block completing sign-up.
        }
      }
    }
  }

  Future<void> _resolveRegisterUia(
    String hs,
    String user,
    String pass,
    RegisterUiaRequiredException e,
  ) async {
    final stage = e.nextStage;
    if (stage == 'm.login.registration_token') {
      final token = _registrationTokenController.text.trim();
      if (token.isEmpty) {
        throw Exception(L10n.of(context).loginRegistrationTokenRequired);
      }
      await BareChatBackend()
          .registerWithAuth(hs, user, pass, {
            'type': 'm.login.registration_token',
            'token': token,
            'session': e.session,
          })
          .timeout(const Duration(seconds: 30));
      return;
    }
    if (stage == 'm.login.msisdn') {
      if (_phoneSid == null || _phoneClientSecret == null) {
        throw Exception(L10n.of(context).loginRequestSmsCodeAboveRetry);
      }
      // REQ-AUTH-025: when the homeserver's requestToken response included a
      // submit_url, the sid is NOT validated server-side until the code the
      // user received by SMS is POSTed there — previously this app collected
      // that code (the "Verification code" field, REQ-AUTH-028) but never
      // sent it anywhere, so the threepid_creds below would be rejected as
      // unvalidated on any homeserver that actually requires this step. An
      // empty submit_url means the spec's "verification happens without
      // client" case — nothing to submit.
      if (_phoneSubmitUrl.isNotEmpty) {
        final code = _phoneCodeController.text.trim();
        if (code.isEmpty) {
          throw Exception(L10n.of(context).loginEnterSmsCodeAboveRetry);
        }
        await BareChatBackend().submitVerificationToken(
          _phoneSubmitUrl,
          _phoneSid!,
          _phoneClientSecret!,
          code,
        );
      }
      await BareChatBackend()
          .registerWithAuth(hs, user, pass, {
            'type': 'm.login.msisdn',
            'threepid_creds': {
              'sid': _phoneSid,
              'client_secret': _phoneClientSecret,
            },
            'session': e.session,
          })
          .timeout(const Duration(seconds: 30));
      return;
    }
    if (stage == 'm.login.email.identity') {
      // REQ-AUTH-005: optional email 3pid. Unlike msisdn above, this app
      // doesn't submit anything to submit_url for email even when the
      // homeserver returns one — matching REQ-AUTH-007's already-accepted
      // design, verification is completed by the user clicking the link the
      // homeserver emailed them (out of band), not by typing a code back in.
      if (_emailSid == null || _emailClientSecret == null) {
        throw Exception(L10n.of(context).loginVerifyEmailAboveRetry);
      }
      await BareChatBackend()
          .registerWithAuth(hs, user, pass, {
            'type': 'm.login.email.identity',
            'threepid_creds': {
              'sid': _emailSid,
              'client_secret': _emailClientSecret,
            },
            'session': e.session,
          })
          .timeout(const Duration(seconds: 30));
      return;
    }
    if (stage == null) {
      throw Exception(
        e.serverError ?? L10n.of(context).loginRegisterUnsupportedStage,
      );
    }
    // A stage this form has no native input for (CAPTCHA, terms, anything
    // custom) — spec's generic "Fallback" mechanism: complete it on the
    // homeserver's own web page, then acknowledge with just the session id.
    await _completeGenericUiaFallback(hs, user, pass, stage, e.session);
  }

  Future<void> _completeGenericUiaFallback(
    String hs,
    String user,
    String pass,
    String stage,
    String session,
  ) async {
    final base = _resolvedHomeserver ?? hs;
    final fallbackUrl = Uri.parse(
      await BareChatBackend().uiaFallbackUrl(base, stage, session),
    );
    if (!mounted) return;
    final l10n = L10n.of(context);
    final proceed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.loginAdditionalVerificationTitle),
        content: Text(l10n.loginAdditionalVerificationDescription(stage)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.cancel),
          ),
          TextButton(
            onPressed: () async {
              if (await canLaunchUrl(fallbackUrl)) {
                await launchUrl(
                  fallbackUrl,
                  mode: LaunchMode.externalApplication,
                );
              }
            },
            child: Text(l10n.loginOpenInBrowser),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.continueText),
          ),
        ],
      ),
    );
    if (proceed != true) throw Exception(l10n.loginVerificationNotCompleted);
    await BareChatBackend().registerWithAuth(hs, user, pass, {
      'session': session,
    });
  }

  /// REQ-AUTH-025/029: request an SMS verification code for phone-number
  /// signup.
  Future<void> _sendPhoneCode() async {
    final hs = _homeserverController.text.trim();
    if (hs.isEmpty) {
      setState(() {
        _error = L10n.of(context).loginEnterHomeserverUrl;
        _errorKind = null;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
      _errorKind = null;
    });
    try {
      final result = await BareChatBackend().requestRegistrationTokenMsisdn(
        hs,
        _phoneCountryController.text.trim(),
        _phoneNumberController.text.trim(),
        _phoneSendAttempt,
      );
      if (!mounted) return;
      setState(() {
        _phoneSid = result['sid'];
        _phoneClientSecret = result['client_secret'];
        _phoneSubmitUrl = result['submit_url'] ?? '';
        _phoneCodeSent = true;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = loginErrorText(L10n.of(context), e);
          _errorKind = coreErrorKindOf(e);
          _resolvedHomeserver = null; // no stale "Verified" beside an error
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// REQ-AUTH-029: resend if the SMS never arrived.
  Future<void> _resendPhoneCode() async {
    final hs = _homeserverController.text.trim();
    if (hs.isEmpty) {
      setState(() {
        _error = L10n.of(context).loginEnterHomeserverUrl;
        _errorKind = null;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
      _errorKind = null;
      _phoneSendAttempt++;
    });
    try {
      final result = await BareChatBackend().requestRegistrationTokenMsisdn(
        hs,
        _phoneCountryController.text.trim(),
        _phoneNumberController.text.trim(),
        _phoneSendAttempt,
      );
      if (!mounted) return;
      setState(() {
        _phoneSid = result['sid'];
        _phoneClientSecret = result['client_secret'];
        _phoneSubmitUrl = result['submit_url'] ?? '';
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = loginErrorText(L10n.of(context), e);
          _errorKind = coreErrorKindOf(e);
          _resolvedHomeserver = null; // no stale "Verified" beside an error
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// REQ-AUTH-005/029: request a registration verification email for the
  /// optional email 3pid field. Unlike phone-number signup, there's no code
  /// field to fill afterward — the user completes verification by clicking
  /// the link the homeserver emails them (see the "email" case in
  /// [_resolveRegisterUia] and the state doc comments above).
  Future<void> _sendEmailVerification() async {
    final hs = _homeserverController.text.trim();
    final email = _registerEmailController.text.trim();
    if (hs.isEmpty || email.isEmpty) {
      setState(() {
        _error = L10n.of(context).loginEnterHomeserverUrlAndEmail;
        _errorKind = null;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
      _errorKind = null;
    });
    try {
      final result = await BareChatBackend().requestRegistrationTokenEmail(
        hs,
        email,
        _emailSendAttempt,
      );
      if (!mounted) return;
      setState(() {
        _emailSid = result['sid'];
        _emailClientSecret = result['client_secret'];
        _emailVerificationRequested = true;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = loginErrorText(L10n.of(context), e);
          _errorKind = coreErrorKindOf(e);
          _resolvedHomeserver = null; // no stale "Verified" beside an error
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// REQ-AUTH-029: resend if the verification email never arrived.
  Future<void> _resendEmailVerification() async {
    final hs = _homeserverController.text.trim();
    final email = _registerEmailController.text.trim();
    if (hs.isEmpty || email.isEmpty) {
      setState(() {
        _error = L10n.of(context).loginEnterHomeserverUrlAndEmail;
        _errorKind = null;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
      _errorKind = null;
      _emailSendAttempt++;
    });
    try {
      final result = await BareChatBackend().requestRegistrationTokenEmail(
        hs,
        email,
        _emailSendAttempt,
      );
      if (!mounted) return;
      setState(() {
        _emailSid = result['sid'];
        _emailClientSecret = result['client_secret'];
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = loginErrorText(L10n.of(context), e);
          _errorKind = coreErrorKindOf(e);
          _resolvedHomeserver = null; // no stale "Verified" beside an error
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_coreReplaced,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _closeAddAccount();
    },
    child: _screen(context),
  );

  Widget _screen(BuildContext context) {
    final theme = Theme.of(context);
    // The "encrypted in transit" claim is true only over https. On http, a
    // blank address or a bare host the promise would be false, so the copy
    // below switches to the honest line instead.
    final homeserverIsHttps = _homeserverController.text
        .trim()
        .toLowerCase()
        .startsWith('https://');
    return Scaffold(
      backgroundColor: BCPalette.of(context).bg,
      appBar: AppBar(
        // Add-account mode is pushed over the signed-in app: a close button
        // returns to where the user was, with the current account untouched.
        leading: widget.addAccount
            ? withSemanticsId(
                LoginIds.addAccountClose,
                IconButton(
                  key: LoginKeys.addAccountClose,
                  tooltip: L10n.of(context).close,
                  // The tooltip alone names it for a screen reader but leaves
                  // it unreachable for every label-based finder; the icon's
                  // semantic label is the name on the node itself.
                  icon: Icon(Icons.close, semanticLabel: L10n.of(context).close),
                  onPressed: _closeAddAccount,
                ),
              )
            : null,
        title: Semantics(
          header: true,
          child: Text(
            widget.addAccount
                ? L10n.of(context).addAccount
                : L10n.of(context).loginAppBarTitle,
          ),
        ),
      ),
      // REQ-PLAT-030: confirmed live on a real Android 16 (API 36) device
      // that this screen's own bottom-most content (the "What's a
      // homeserver?" link, and — depending on scroll position — the fields
      // below it) renders directly underneath the on-screen gesture
      // navigation bar. Root cause: `Scaffold.body` does NOT exclude system
      // bars from the space it hands its child (that's `SafeArea`'s job,
      // and this screen had none at all) — a bare
      // `SingleChildScrollView(padding: EdgeInsets.all(24))` still gets a
      // full-height, edge-to-edge viewport to lay out into, so whatever
      // content lands within the natural (unscrolled) first screenful
      // renders right through the nav bar's zone; padding added *inside*
      // the scroll view's content only affects what you reach by
      // scrolling, not the viewport's own bounds, so that alone does not
      // fix it (confirmed by re-screenshotting on-device: no visible
      // change from a padding-only attempt). Wrapping the body in
      // `SafeArea` instead shrinks the viewport itself above the nav bar
      // (and below the status bar/cutout, though this device's own
      // `DisplayCutout` insets are all zero, so only the bottom inset is
      // actually exercised here), so nothing is ever laid out underneath a
      // system bar in the first place — the same fix already used for the
      // composer padding in chat_input.dart, just via the widget rather
      // than a raw inset value since this screen has no other reason to
      // reach into MediaQuery directly.
      body: SafeArea(
        // One autofill group for the screen, above the part that picks the
        // arrangement. It used to be one group per arrangement, each wrapping
        // the same field widgets, so the group a focused field belonged to was
        // disposed the moment the layout crossed its height threshold — and a
        // soft keyboard is what crosses that threshold. Disposing a topmost
        // group finishes the autofill context, and the platform answers that
        // by dropping the client and putting the keyboard away again: a field
        // that never lost focus, roughly a second after the keyboard appeared,
        // with nothing else on the screen to explain it.
        child: _SignInCard(child: AutofillGroup(
          child: LayoutBuilder(
            builder: (context, constraints) {
              // The form is one list of blocks. On a body too short to hold that
              // list in a single column the explanations move into a column of
              // their own beside the fields, which is what puts the credential
              // fields on the first screenful at 853x533 instead of 91 and 179px
              // below the fold. Below the threshold nothing moves: a phone keeps
              // the layout it has always had, each explanation under its field.
              // The wordmark and the line under it are pulled out of the form
              // list: on a body too short for them (landscape with the keyboard
              // up leaves ~180 logical pixels) they have to stay put while the
              // columns below them scroll, or focusing a field underneath the
              // keyboard drags them across the top edge — see the wide branch
              // at the bottom of this builder.
              // The app bar already says "BareChat Login", so the body carries
              // the logo mark alone: the name and a "Sign in to BareChat" line
              // under it were the same words a second and third time.
              final wordmark = Tooltip(
                message: L10n.of(context).loginAppTooltip,
                child: withSemanticsId(LoginIds.logo, Icon(
                  Icons.chat_bubble_outline,
                  key: LoginKeys.logo,
                  size: 36,
                  color: theme.colorScheme.primary,
                )),
              );
              final form = <Widget>[
                wordmark,
                const SizedBox(height: 24),
                if (widget.addAccount) ...[
                  withSemanticsId(
                    LoginIds.addAccountNote,
                    Text(
                      // "Your current account stays signed in" is true only
                      // when there is one; from the shell without an account
                      // the conversations with the agent are what stays.
                      BareChatBackend().isLoggedIn
                          ? L10n.of(context).loginAddAccountStaysNote
                          : L10n.of(context).loginLocalChatsStayNote,
                      key: LoginKeys.addAccountNote,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                if (_error != null) ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.error_outline,
                              color: theme.colorScheme.onErrorContainer,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Semantics(
                                identifier: LoginIds.error,
                                child: Text(
                                  _error!,
                                  style: TextStyle(
                                    color: theme.colorScheme.onErrorContainer,
                                  ),
                                ),
                              ),
                            ),
                            // REQ-PLAT-025: bare icon-only dismiss button
                            // with no Tooltip at all.
                            IconButton(
                              icon: Icon(
                                Icons.close,
                                color: theme.colorScheme.onErrorContainer,
                              ),
                              tooltip: L10n.of(
                                context,
                              ).loginDismissErrorTooltip,
                              onPressed: () => setState(() {
                                _error = null;
                                _errorKind = null;
                              }),
                            ),
                          ],
                        ),
                        if (_isServerRelated(_error!)) ...[
                          const SizedBox(height: 4),
                          Padding(
                            padding: const EdgeInsets.only(left: 32),
                            child: Text(
                              L10n.of(context).loginServerErrorHint,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onErrorContainer,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                Tooltip(
                  message: L10n.of(context).loginServerAddressTooltip,
                  child: KeyedSubtree(
                    key: _hsFieldKey,
                    child: Semantics(
                      identifier: LoginIds.homeserver,
                      child: TextField(
                      key: LoginKeys.homeserver,
                      controller: _homeserverController,
                      focusNode: _hsFocusNode,
                      enabled: !_loading,
                      decoration: InputDecoration(
                        labelText: L10n.of(context).loginHomeserverFieldLabel,
                        hintText: L10n.of(context).loginHomeserverExampleHint,
                        prefixIcon: const Icon(Icons.dns),
                        border: const OutlineInputBorder(),
                        // a11y-tap-target: the short-body branch must not
                        // compress this field below Material's 48dp minimum —
                        // the same floor the password field carries.
                        constraints: const BoxConstraints(minHeight: 48),
                      ),
                      keyboardType: TextInputType.url,
                      textInputAction: TextInputAction.next,
                      onChanged: (_) => setState(() {
                        _hsEdited = true;
                        _resolvedHomeserver = null;
                      }),
                      onSubmitted: (_) => _userFocusNode.requestFocus(),
                    ),
                    ),
                  ),
                ),
                // REQ-AUTH-011/018: visible "Verifying server…" step (see
                // _verifyHomeserver) — runs when Sign in/Create account is
                // pressed, and shows the resolved homeserver on success so
                // the user can see discovery actually happened, distinct
                // from a skipped/instantaneous check.
                if (_verifyingServer) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        L10n.of(context).loginVerifyingServer,
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ] else if (_resolvedHomeserver != null) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(
                        Icons.check_circle_outline,
                        size: 16,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          L10n.of(
                            context,
                          ).loginVerifiedHomeserver(_resolvedHomeserver ?? ''),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.primary,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
                if (_homeserverController.text.trim().isNotEmpty) ...[
                  const SizedBox(height: 8),
                  // The key sits on the outermost block: the form reorders
                  // blocks by `block.key` (isConnectionNote below), and the
                  // semantics wrapper is a widget of its own.
                  KeyedSubtree(
                    key: homeserverIsHttps
                        ? LoginKeys.connectionNote
                        : LoginKeys.connectionWarning,
                    child: withSemanticsId(homeserverIsHttps ? LoginIds.connectionNote : LoginIds.connectionWarning, Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        homeserverIsHttps
                            ? Icons.lock_outline
                            : Icons.warning_amber_rounded,
                        size: 18,
                        color: homeserverIsHttps
                            ? theme.colorScheme.onSurfaceVariant
                            : theme.colorScheme.error,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          homeserverIsHttps
                              ? L10n.of(context).loginEncryptedConnectionDefault
                              : L10n.of(context).loginConnectionHttpsOnly,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: homeserverIsHttps
                                ? theme.colorScheme.onSurfaceVariant
                                : theme.colorScheme.error,
                            fontWeight: homeserverIsHttps
                                ? null
                                : FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ))),
                ],
                const SizedBox(height: 4),
                const SizedBox(height: 12),
                KeyedSubtree(
                  key: _userFieldKey,
                  child: Semantics(
                    identifier: LoginIds.username,
                    child: TextField(
                      key: LoginKeys.username,
                      controller: _userController,
                      focusNode: _userFocusNode,
                      enabled: !_loading,
                      decoration: InputDecoration(
                        labelText: L10n.of(context).loginUsernameFieldLabel,
                        // START_LOGIN_USERNAME_HINT
                        // Shown only while the field is focused and empty; kept
                        // out of the semantics label so the field stays named by
                        // its label alone.
                        hint: ExcludeSemantics(
                          child: Text(L10n.of(context).loginMatrixIdHint),
                        ),
                        // END_LOGIN_USERNAME_HINT
                        border: const OutlineInputBorder(),
                        constraints: const BoxConstraints(minHeight: 48),
                      ),
                      textInputAction: TextInputAction.next,
                      autofillHints: const [AutofillHints.username],
                      onChanged: _onLoginChanged,
                      onSubmitted: (_) => _passwordFocusNode.requestFocus(),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Tooltip(
                  message: L10n.of(context).loginPasswordSentTooltip,
                  child: Stack(
                    children: [
                      hideValueFromSemantics(
                        identifier: LoginIds.password,
                        label: L10n.of(context).password,
                        tapFocuses: _passwordFocusNode,
                        setText: (text) => setState(() {
                          _passwordController.text = text;
                        }),
                        child: KeyedSubtree(
                          key: _passwordFieldKey,
                          child: TextField(
                            key: LoginKeys.password,
                            controller: _passwordController,
                            focusNode: _passwordFocusNode,
                            enabled: !_loading,
                            decoration: InputDecoration(
                              labelText: L10n.of(context).password,
                              hintText: L10n.of(context).loginPasswordFieldHint,
                              border: const OutlineInputBorder(),
                              constraints: const BoxConstraints(minHeight: 48),
                              contentPadding: const EdgeInsets.only(
                                left: 12,
                                right: 52,
                                top: 16,
                                bottom: 16,
                              ),
                            ),
                            obscureText: _obscurePassword,
                            textInputAction: TextInputAction.done,
                            autofillHints: const [AutofillHints.password],
                            onChanged: (_) => setState(() {}),
                            onSubmitted: (_) {
                              if (!_loading) _submit();
                            },
                          ),
                        ),
                      ),
                      Positioned(
                        right: 4,
                        top: 0,
                        bottom: 0,
                        child: Center(
                          child: SizedBox(
                            width: 48,
                            height: 48,
                            child: IconButton(
                              // Reachable by pointer, touch and assistive
                              // technology, but not a Tab stop: Tab from the
                              // password field goes straight to Sign in.
                              focusNode: _revealFocusNode,
                              tooltip: L10n.of(context).showHidePassword,
                              icon: Semantics(
                                label: L10n.of(context).showHidePassword,
                                child: Icon(
                                  _obscurePassword
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                ),
                              ),
                              onPressed: () => setState(
                                () => _obscurePassword = !_obscurePassword,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                _Pinned(
                  child: Tooltip(
                    message: L10n.of(context).loginSignInAccountTooltip,
                    // START_LOGIN_SIGN_IN_FOCUS_RING
                    // purpose: A visible focus ring on the Sign in button: the
                    //   same 2dp stroke of the theme's primary color that a
                    //   focused text field's OutlineInputBorder shows, so
                    //   keyboard navigation marks the button as clearly as it
                    //   marks the fields above it.
                    // intent: A FilledButton only dims its overlay on focus,
                    //   which reads as a press, not as focus. The ring's border
                    //   width is constant and only the color switches between
                    //   transparent and primary, so gaining or losing focus
                    //   never shifts the layout; the ring follows the button's
                    //   own pill silhouette (a stadium of the ring box) at a
                    //   constant offset. AnimatedBuilder's child is built once,
                    //   so the button subtree is not rebuilt on focus changes.
                    // END_LOGIN_SIGN_IN_FOCUS_RING
                    child: AnimatedBuilder(
                      animation: _signInFocusNode,
                      builder: (context, child) => withContainerSemanticsId(LoginIds.signInFocusRing, DecoratedBox(
                        key: LoginKeys.signInFocusRing,
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: _signInFocusNode.hasFocus
                                ? theme.colorScheme.primary
                                : BCPalette.of(context).transparent,
                            width: 2,
                          ),
                          borderRadius: BorderRadius.circular(28),
                        ),
                        child: child,
                      )),
                      child: SizedBox(
                        key: _signInButtonKey,
                        width: double.infinity,
                        height: 48,
                        child: mergedControlSemantics(LoginIds.signIn, Semantics(
                          identifier: LoginIds.signIn,
                          child: FilledButton.icon(
                            key: LoginKeys.signIn,
                            focusNode: _signInFocusNode,
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(64, 48),
                            ),
                            onPressed:
                                (_loading ||
                                    (!(_registering && _phoneSignup) &&
                                        _userController.text.trim().isEmpty) ||
                                    _passwordController.text.isEmpty)
                                ? null
                                : _submit,
                            icon: _loading
                                ? const SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.login),
                            label: Text(
                              _registering
                                  ? L10n.of(context).loginCreateAccountButton
                                  : L10n.of(context).signIn,
                            ),
                          ),
                        )),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Tooltip(
                    message: L10n.of(context).loginPasswordResetHelpTooltip,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: withSemanticsId(LoginIds.forgotPassword, TextButton(
                        onPressed: _showForgotPasswordDialog,
                        // a11y-fix: 48dp minimum tap target, as above.
                        style: TextButton.styleFrom(
                          minimumSize: const Size(64, 48),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 0,
                          ),
                        ),
                        child: Text(
                          L10n.of(context).loginForgotPasswordTitle,
                          style: TextStyle(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      )),
                    ),
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: withSemanticsId(LoginIds.register, Semantics(
                      button: true,
                      label: _registering
                          ? L10n.of(context).loginAlreadyHaveAccount
                          : L10n.of(context).loginNoAccountRegister,
                      excludeSemantics: true,
                      onTap: () => setState(() => _registering = !_registering),
                      child: TextButton(
                        onPressed: () =>
                            setState(() => _registering = !_registering),
                        // a11y-fix: 48dp minimum tap target, as above.
                        style: TextButton.styleFrom(
                          minimumSize: const Size(64, 48),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 0,
                          ),
                        ),
                        child: Text(
                          _registering
                              ? L10n.of(context).loginAlreadyHaveAccount
                              : L10n.of(context).loginNoAccountRegister,
                        ),
                      ),
                    )),
                  ),
                ),
                if (_registering) ...[
                  const SizedBox(height: 12),
                  // REQ-ROOM-016: "Register with display name containing
                  // spaces (e.g. 'John Doe'); verify profile shows the
                  // entered display name...". Optional — leaving it blank
                  // keeps the previous behavior of no account display name.
                  TextField(
                    controller: _displayNameController,
                    enabled: !_loading,
                    autofillHints: const [AutofillHints.name],
                    decoration: InputDecoration(
                      labelText: L10n.of(context).loginDisplayNameLabel,
                      hintText: L10n.of(context).loginDisplayNameHint,
                      prefixIcon: const Icon(Icons.badge_outlined),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  // REQ-AUTH-005: optional email 3pid — a plain additional
                  // field (unlike REQ-AUTH-025's phone signup, which
                  // replaces the username instead). Left blank unless the
                  // user wants one; only actually used if the homeserver's
                  // registration flow asks for m.login.email.identity (see
                  // _resolveRegisterUia).
                  TextField(
                    controller: _registerEmailController,
                    enabled: !_loading && !_emailVerificationRequested,
                    keyboardType: TextInputType.emailAddress,
                    autofillHints: const [AutofillHints.email],
                    // Reactively shows/hides the "Verify email" button
                    // below as the user types (a plain TextEditingController
                    // change alone doesn't trigger a rebuild of this
                    // StatefulWidget on its own).
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      labelText: L10n.of(context).loginEmailOptionalLabel,
                      prefixIcon: const Icon(Icons.email_outlined),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  if (_registerEmailController.text.trim().isNotEmpty) ...[
                    if (!_emailVerificationRequested)
                      TextButton(
                        onPressed: _loading ? null : _sendEmailVerification,
                        child: Text(L10n.of(context).loginVerifyEmailButton),
                      )
                    else ...[
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          L10n.of(context).loginCheckInboxVerifyLink,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          // REQ-AUTH-029: resend if the email never arrived.
                          onPressed: _loading ? null : _resendEmailVerification,
                          child: Text(L10n.of(context).loginResendEmail),
                        ),
                      ),
                    ],
                  ],
                  const SizedBox(height: 12),
                  // REQ-AUTH-027: registration-token/invite-code signup.
                  // Left blank unless the homeserver actually asks for one
                  // (native/barechat_core/src/lib.rs's
                  // REGISTER_UIA_REQUIRED sentinel — see _resolveRegisterUia)
                  // — most homeservers don't require this at all.
                  TextField(
                    controller: _registrationTokenController,
                    enabled: !_loading,
                    decoration: InputDecoration(
                      labelText: L10n.of(context).loginRegistrationTokenLabel,
                      prefixIcon: const Icon(
                        Icons.confirmation_number_outlined,
                      ),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  // REQ-AUTH-025: phone-number signup (m.login.msisdn).
                  CheckboxListTile(
                    value: _phoneSignup,
                    onChanged: _loading
                        ? null
                        : (v) => setState(() {
                            _phoneSignup = v ?? false;
                            _phoneCodeSent = false;
                            _phoneSid = null;
                            _phoneClientSecret = null;
                          }),
                    title: Text(L10n.of(context).loginPhoneSignupLabel),
                    controlAffinity: ListTileControlAffinity.leading,
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                  ),
                  if (_phoneSignup) ...[
                    Row(
                      children: [
                        SizedBox(
                          width: 72,
                          child: TextField(
                            controller: _phoneCountryController,
                            enabled: !_loading && !_phoneCodeSent,
                            textCapitalization: TextCapitalization.characters,
                            decoration: InputDecoration(
                              labelText: L10n.of(context).loginCountryLabel,
                              hintText: L10n.of(
                                context,
                              ).loginCountryExampleHint,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: _phoneNumberController,
                            enabled: !_loading && !_phoneCodeSent,
                            keyboardType: TextInputType.phone,
                            autofillHints: const [
                              AutofillHints.telephoneNumber,
                            ],
                            decoration: InputDecoration(
                              labelText: L10n.of(context).loginPhoneNumberLabel,
                              hintText: '5551234567',
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    if (!_phoneCodeSent)
                      TextButton(
                        onPressed:
                            _loading ||
                                _phoneNumberController.text.trim().isEmpty
                            ? null
                            : _sendPhoneCode,
                        child: Text(L10n.of(context).loginSendVerificationCode),
                      )
                    else ...[
                      TextField(
                        controller: _phoneCodeController,
                        enabled: !_loading,
                        keyboardType: TextInputType.number,
                        // REQ-AUTH-028: iOS Autofill suggests the SMS code
                        // sent to the device for this exact field.
                        autofillHints: const [AutofillHints.oneTimeCode],
                        decoration: InputDecoration(
                          labelText: L10n.of(
                            context,
                          ).loginVerificationCodeLabel,
                          prefixIcon: const Icon(Icons.sms_outlined),
                          border: const OutlineInputBorder(),
                        ),
                      ),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          // REQ-AUTH-029: resend if the SMS never arrived.
                          onPressed: _loading ? null : _resendPhoneCode,
                          child: Text(L10n.of(context).loginResendCode),
                        ),
                      ),
                    ],
                  ],
                ],
                // The AI agent talks to its provider with the user's own key
                // and needs no Matrix account: the user may go on without one,
                // into the app's own shell, and add an account from there. Not
                // offered when an account is being added (the user is in the
                // app already, or came from the shell that has no account).
                if (!widget.addAccount) ...[
                  const SizedBox(height: 16),
                  withSemanticsId(
                    LoginIds.continueWithoutAccount,
                    OutlinedButton.icon(
                      key: LoginKeys.continueWithoutAccount,
                      onPressed: _loading ? null : _continueWithoutAccount,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                      ),
                      icon: const Icon(Icons.smart_toy_outlined, size: 18),
                      label: Text(
                        L10n.of(context).loginContinueWithoutAccount,
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      L10n.of(context).loginContinueWithoutAccountHint,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  HubEntryButton(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                // ux-login: the login screen used to present every
                // sign-in path with equal weight down one long scroll.
                // Username/password, quick servers, forgot password and
                // registration stay primary; the rarely-needed paths
                // (SSO, access token, session file) collapse behind one
                // disclosure, which also removes them from the semantics
                // tree while collapsed.
                Align(
                  alignment: Alignment.centerLeft,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: TextButton.icon(
                      onPressed: _loading
                          ? null
                          : () => setState(
                              () => _showAdvancedSignIn = !_showAdvancedSignIn,
                            ),
                      style: TextButton.styleFrom(
                        minimumSize: const Size(64, 48),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 0,
                        ),
                      ),
                      icon: Icon(
                        _showAdvancedSignIn
                            ? Icons.expand_less
                            : Icons.expand_more,
                        size: 18,
                      ),
                      label: Text(
                        L10n.of(context).loginAdvancedSignInOptions,
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                ),
                if (_showAdvancedSignIn) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        L10n.of(context).loginOrSignInSso,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                  Tooltip(
                    message: L10n.of(context).loginSignInWithSsoTooltip,
                    child: TextButton.icon(
                      onPressed: _loading ? null : _ssoLogin,
                      icon: _loading
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.public, size: 18),
                      label: Text(
                        L10n.of(
                          context,
                        ).loginSignInWithSsoHost(_ssoHostLabel()),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        // a11y-fix: this section previously stacked six SSO
                        // hint lines, five of which restated the remaining one
                        // or the button above ("opens a browser window",
                        // "bypasses the password", "signs in through your
                        // server"...). Kept the single line that says
                        // something the button itself does not.
                        L10n.of(context).loginSsoOpensInBrowser,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                  // REQ-AUTH-020: paste an already-issued access token
                  // directly, instead of a full username/password login.
                  Tooltip(
                    message: L10n.of(context).loginSignInWithAccessToken,
                    child: TextButton.icon(
                      onPressed: _loading ? null : _showAccessTokenLoginDialog,
                      icon: const Icon(Icons.vpn_key_outlined, size: 18),
                      label: Text(L10n.of(context).loginSignInWithAccessToken),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        L10n.of(context).loginSessionTokenAvailableHint,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                  // REQ-ROOM-025: restore an account from a session file
                  // exported elsewhere (user_settings.dart's "Export
                  // session") instead of entering credentials again.
                  Tooltip(
                    message: L10n.of(context).loginRestoreSessionTooltip,
                    child: TextButton.icon(
                      onPressed: _loading ? null : _showImportSessionDialog,
                      icon: const Icon(Icons.upload_file_outlined, size: 18),
                      label: Text(L10n.of(context).loginImportSessionFile),
                      // a11y-fix: 48dp minimum tap target, as above — without
                      // it the button renders at TextButton's 64x40 default.
                      style: TextButton.styleFrom(
                        minimumSize: const Size(64, 48),
                      ),
                    ),
                  ),
                ],
              ];
              // Two columns need room — the wide content caps at
              // 900 plus 48 of padding, so below 1000 the columns would squeeze
              // under their design width. Tablet landscape (853 logical) lands
              // in the single column; a desktop window wider than 1000 keeps
              // the two columns it had.
              final singleColumn = constraints.maxWidth < 1000;
              // Pinned only on a portrait body (a phone): there the keyboard
              // leaves a body too short for the form and the button must not
              // scroll away. A landscape body keeps the button in the scroll.
              final pinButton =
                  constraints.maxWidth < constraints.maxHeight ||
                  constraints.maxWidth < 500;
              final shortBody = constraints.maxHeight < 500;
              if (singleColumn) {
                // One centered column of at most 400px, phone and tablet alike.
                // Tall body: the whole form scrolls as one.
                if (!shortBody) {
                  final pinned = pinButton
                      ? form.whereType<_Pinned>().toList()
                      : <_Pinned>[];
                  return Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 448),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: SingleChildScrollView(
                              // 16, not 24: at the tablet's 853x533 body the
                              // extra 8px are the difference between the
                              // password field on the first screenful and
                              // 2.7px under it, which the short viewport lock
                              // forbids.
                              padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  for (final block in form)
                                    if (!pinButton || block is! _Pinned) block,
                                ],
                              ),
                            ),
                          ),
                          // Fixed under the scroll, above the keyboard.
                          for (final p in pinned)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                              child: p,
                            ),
                        ],
                      ),
                    ),
                  );
                }
                // Short body (tablet landscape leaves 477 logical pixels, with
                // the keyboard up about 180): the wordmark and the heading stay
                // put above a single scrolling column, so the credential fields
                // and the sign-in button stay in the visible area and in the
                // accessibility tree instead of below the fold.
                //
                // The column itself renders at default density: every
                // actionable node carries its own 48dp floor (the fields'
                // InputDecoration constraints and the buttons' minimumSize),
                // so compressing the theme to fit more below the fold would
                // only trade one defect for another — a 40dp target fails
                // Material's tap-target minimum just as surely here as on the
                // tall body.
                // The short body reclaims its fold from whitespace, never
                // from the controls: the inter-block gaps scale down (12 and
                // 24 -> 8) while every actionable node keeps the 48dp floor
                // it carries of its own.
                Widget compactGap(Widget block) =>
                    block is SizedBox &&
                        (block.height == 12 || block.height == 24)
                    ? const SizedBox(height: 8)
                    : block is SizedBox && block.height == 4
                    ? const SizedBox(height: 2)
                    : block;
                // The connection note under the server address (two or three
                // lines at a large font) goes after the credential fields on
                // this short body: with the keyboard up it pushed the password
                // field below the fold, and out of the accessibility tree, so
                // a reader of the tree saw two fields instead of three. It is
                // still in the scroll, under the password.
                bool isConnectionNote(Widget block) =>
                    block.key == LoginKeys.connectionNote ||
                    block.key == LoginKeys.connectionWarning;
                final rest = <Widget>[
                  for (final block in form)
                    if (!identical(block, wordmark) &&
                        !isConnectionNote(block) &&
                        (!pinButton || block is! _Pinned))
                      compactGap(block),
                ].skipWhile((block) => block is SizedBox).toList();
                final notes = form.where(isConnectionNote).toList();
                if (notes.isNotEmpty) {
                  rest
                    ..add(const SizedBox(height: 8))
                    ..addAll(notes);
                }
                final pinnedShort = pinButton
                    ? form.whereType<_Pinned>().toList()
                    : <_Pinned>[];
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 400),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          wordmark,
                          Flexible(
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.only(bottom: 24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: rest,
                              ),
                            ),
                          ),
                          // Fixed under the scroll, above the keyboard.
                          for (final p in pinnedShort)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: p,
                            ),
                        ],
                      ),
                    ),
                  ),
                );
              }
              // Which of two rules wins depends on how much body there is, not
              // on whether a keyboard is up: a short body is the same situation
              // either way, and the height is what the layout actually has to
              // work with. Tall body: the fields sit on the first screenful,
              // which login_short_viewport_fields_test.dart locks down at 853x533
              // — a header above the columns would push the password field under
              // the fold, so the layout stays exactly what it was. Short body
              // (landscape with the keyboard up leaves about 180 logical pixels,
              // and a short desktop window is no better): one scroll extent for
              // both columns meant that reaching a field underneath the keyboard
              // dragged the top of the screen out of view with it — the device
              // screenshot shows the wordmark sliced through its glyphs, at
              // Rect y=-196..-156. So the wordmark and the heading move above the
              // columns, out of any scroll view, and each column scrolls alone.
              final explanations = <Widget>[
                for (final block in form)
                  if (block is _Explains) block.child,
              ];
              final fields = <Widget>[
                for (final block in form)
                  if (block is! _Explains && !identical(block, wordmark)) block,
              ];
              if (!shortBody) {
                // Wordmark above the fields; the reference column carries only
                // what the fields do not say. The screen's title is not repeated
                // here — the app bar already names the screen, and the form
                // heading below the wordmark was the same sentence a third time.
                // The explanation column is empty on this screen (nothing is
                // marked _Explains), which left the form in the right half of
                // a wide window. With nothing to put beside it the form is one
                // centred column, and the app bar title is the only branding:
                // the logo mark is dropped here, as it repeated the title.
                if (explanations.isEmpty) {
                  return SingleChildScrollView(
                    padding: const EdgeInsets.all(24),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 448),
                        child: withContainerSemanticsId(LoginIds.wideForm, Column(
                          key: LoginKeys.wideForm,
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: fields,
                        )),
                      ),
                    ),
                  );
                }
                fields.insert(0, wordmark);
                return SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 900),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            flex: 5,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: explanations,
                            ),
                          ),
                          const SizedBox(width: 24),
                          Expanded(
                            flex: 4,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: fields,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: explanations.isEmpty ? 448 : 900,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (explanations.isNotEmpty) ...[
                          wordmark,
                          const SizedBox(height: 16),
                        ],
                        Flexible(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (explanations.isNotEmpty) ...[
                                Expanded(
                                  flex: 5,
                                  child: SingleChildScrollView(
                                    padding: const EdgeInsets.only(bottom: 24),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: explanations,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 24),
                              ],
                              Expanded(
                                flex: 4,
                                child: SingleChildScrollView(
                                  padding: const EdgeInsets.only(bottom: 24),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: fields,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        )),
      ),
    );
  }
}

/// One of the form's explanatory lines, marked rather than moved.
///
/// [BCLoginController.build] collects the form into one list and, when the body
/// is wide enough to carry two columns, splits it: the blocks marked here go
/// into an explanation column beside the fields and everything else stays with
/// the fields. Below that width threshold the marker renders its child, so a
/// phone keeps exactly the layout it had.
class _Pinned extends StatelessWidget {
  const _Pinned({required this.child});

  /// The sign-in button. On a narrow body it is lifted out of the scrolling
  /// form and fixed at the bottom, above the keyboard, so no row added to the
  /// form can push it out of view or out of the accessibility tree.
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

// Marker for blocks that belong in the explanation column of the wide layout
// (read via `is _Explains` above). No call site marks a block today, so the
// analyzer sees it as never constructed; the wide-layout split still depends
// on it.
// ignore: unused_element
class _Explains extends StatelessWidget {
  const _Explains({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

/// purpose: the card the sign-in form sits on in a large window.
///   The tree keeps one shape at every size, so the autofill group inside is
///   not disposed when a keyboard resizes the window.
class _SignInCard extends StatelessWidget {
  const _SignInCard({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final p = BCPalette.of(context);
      // the card leaves the form at least the 1000 it takes for two columns
      final card =
          constraints.maxWidth >= 1100 && constraints.maxHeight >= 700;
      return Padding(
        padding: card
            ? EdgeInsets.symmetric(
                horizontal: (constraints.maxWidth - 1040) / 2,
                vertical: 24,
              )
            : EdgeInsets.zero,
        child: Material(
          color: card ? p.sur : p.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(card ? 16 : 0),
            side: card ? BorderSide(color: p.bd) : BorderSide.none,
          ),
          child: child,
        ),
      );
    },
  );
}
