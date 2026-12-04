// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// BareChat auth-test-infra live verification (REQ-AUTH-001/005/006/007/009/
// 010/017) — runs BareChat's real, unmodified FFI/Rust auth code against
// the fresh, disposable docker-compose stack in scripts/authtest/ (a real
// Dex OIDC provider + Synapse, and a real MailHog mail sink + a second
// Synapse configured to require email verification). See
// scripts/authtest/docker-compose.yml for what's running and
// scripts/authtest/drive_oidc_login.py for how the OIDC browser round trip
// is driven (this environment has no headless browser to click through
// Dex's login form itself).
//
// Every network call in this file — to the real Synapse instances, and to
// MailHog's real HTTP API to read back real captured mail — goes over the
// wire to genuinely running servers. Nothing here is a mock.
//
//   dart run tool/e2e_authtest_check.dart
//
// Env vars (all optional except E2E_OIDC_LOGIN_TOKEN for the SSO section):
//   E2E_OIDC_HS          default http://localhost:8010
//   E2E_OIDC_LOGIN_TOKEN required for the SSO section (mint one with
//                        `python3 scripts/authtest/drive_oidc_login.py` —
//                        run it immediately before this, login tokens are
//                        single-use and short-lived)
//   E2E_EMAIL_HS         default http://localhost:8011
//   E2E_MAILHOG_API      default http://localhost:8025
//
// Exits 0 on success (or all-skip), 1 if any check fails.
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'package:ffi/ffi.dart';
import 'package:http/http.dart' as http;

// barechat_init(db_path, store_key) — store_key is the base64 at-rest
// key for the store; nullptr/empty means "unencrypted", which is what
// these harnesses want. Kept in sync with the real C ABI by
// scripts/check_raw_ffi_arity.py.
typedef _InitN = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _InitD = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _DestroyN = Void Function(Pointer<Void>);
typedef _DestroyD = void Function(Pointer<Void>);
typedef _LoginN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _LoginD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _AuthPollN = Pointer<Utf8> Function(Pointer<Void>);
typedef _AuthPollD = Pointer<Utf8> Function(Pointer<Void>);
typedef _JobPollN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _JobPollD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _FreeN = Void Function(Pointer<Utf8>);
typedef _FreeD = void Function(Pointer<Utf8>);
typedef _IsLoggedInN = Int32 Function(Pointer<Void>);
typedef _IsLoggedInD = int Function(Pointer<Void>);
typedef _UserIdN = Pointer<Utf8> Function(Pointer<Void>);
typedef _UserIdD = Pointer<Utf8> Function(Pointer<Void>);
typedef _HandleStrStrI32N = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _HandleStrStrI32D = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _SyncN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _SyncD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _HandleStrI32N = Int32 Function(Pointer<Void>, Pointer<Utf8>);
typedef _HandleStrI32D = int Function(Pointer<Void>, Pointer<Utf8>);
// handle + 4 strings -> i32 (barechat_register_with_auth,
// barechat_confirm_password_reset).
typedef _Handle4StrI32N = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _Handle4StrI32D = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
// handle + 2 strings + i32 -> i32 (barechat_request_registration_token_email).

final _oidcHs = Platform.environment['E2E_OIDC_HS'] ?? 'http://localhost:8010';
final _oidcToken = Platform.environment['E2E_OIDC_LOGIN_TOKEN'];
final _emailHs = Platform.environment['E2E_EMAIL_HS'] ?? 'http://localhost:8011';
final _mailhogApi = Platform.environment['E2E_MAILHOG_API'] ?? 'http://localhost:8025';

int _failures = 0;
void check(String name, bool ok, [String? detail]) {
  if (ok) {
    print('PASS  $name');
  } else {
    _failures++;
    print('FAIL  $name${detail != null ? ' — $detail' : ''}');
  }
}

Pointer<Utf8> _s(String v) => v.toNativeUtf8(allocator: malloc);

Future<String> _await(
  Pointer<Void> h,
  Pointer<Utf8> Function(Pointer<Void>) poll,
  _FreeD freeStr, {
  int maxIters = 300,
}) async {
  for (var i = 0; i < maxIters; i++) {
    final p = poll(h);
    final s = p.toDartString();
    freeStr(p);
    if (s != '{}') return s;
    await Future.delayed(const Duration(milliseconds: 100));
  }
  return '{"error":"timeout"}';
}

/// Starts a job-based FFI call via [start] and awaits it, retrying (a fresh
/// [start] call, not just re-polling) if it hits [_await]'s own give-up
/// timeout — mirrors tool/e2e_server_check.dart's `_awaitJobRetrying`,
/// which documents the same underlying cause: this project's Docker
/// port-forwarding to the local Synapse container occasionally drops a
/// single outgoing request into a black hole (reproduced there down to a
/// specific `client.send()` call that never resolves) rather than any
/// server-side or logic slowness. A retry opens a genuinely fresh
/// connection, so it doesn't mask a real, repeatable failure.
Future<String> _awaitJobRetrying(
  Pointer<Void> h,
  int Function() start,
  Pointer<Utf8> Function(Pointer<Void>) poll,
  _FreeD freeStr, {
  int attempts = 3,
  int maxIters = 300,
}) async {
  String result = '{"error":"never started"}';
  for (var attempt = 0; attempt < attempts; attempt++) {
    final rc = start();
    if (rc != 0) return '{"error":"start failed rc=$rc"}';
    result = await _await(h, poll, freeStr, maxIters: maxIters);
    if (result != '{"error":"timeout"}') return result;
    print('   (retrying after a stuck-connection timeout, attempt ${attempt + 2}/$attempts)');
  }
  return result;
}

/// Extracts the `session` field from a `REGISTER_UIA_REQUIRED:<json>`
/// sentinel embedded in an authPoll error string (see native/barechat_core/
/// src/lib.rs's `uiaa_payload_json`/`REGISTER_UIA_REQUIRED`).
String? _extractUiaSession(String authPollResult) {
  final outer = jsonDecode(authPollResult) as Map<String, dynamic>;
  final err = outer['error']?.toString() ?? '';
  const marker = 'REGISTER_UIA_REQUIRED:';
  final idx = err.indexOf(marker);
  if (idx == -1) return null;
  final inner = jsonDecode(err.substring(idx + marker.length)) as Map<String, dynamic>;
  return inner['session']?.toString();
}

bool _uiaNamesStage(String authPollResult, String stage) {
  final outer = jsonDecode(authPollResult) as Map<String, dynamic>;
  final err = outer['error']?.toString() ?? '';
  return err.contains(stage);
}

/// Polls MailHog's real HTTP API (GET /api/v2/messages) for a message sent
/// to [toAddress] whose Subject contains [subjectContains], and returns its
/// decoded text/plain body. Real HTTP calls against a real running MailHog
/// container each time — no caching/mocking.
Future<String?> _fetchEmailBody(
  String toAddress,
  String subjectContains, {
  int maxAttempts = 30,
}) async {
  for (var attempt = 0; attempt < maxAttempts; attempt++) {
    final resp = await http.get(Uri.parse('$_mailhogApi/api/v2/messages?limit=100'));
    if (resp.statusCode == 200) {
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final items = (data['items'] as List).cast<Map<String, dynamic>>();
      for (final item in items) {
        final headers = (item['Content'] as Map<String, dynamic>)['Headers'] as Map<String, dynamic>;
        final toList = ((headers['To'] as List?) ?? const []).map((e) => e.toString());
        final subjList = ((headers['Subject'] as List?) ?? const []).map((e) => e.toString());
        if (toList.any((t) => t.contains(toAddress)) && subjList.any((s) => s.contains(subjectContains))) {
          final parts = ((item['MIME'] as Map<String, dynamic>?)?['Parts'] as List?) ?? const [];
          for (final part in parts.cast<Map<String, dynamic>>()) {
            final ctHeader = ((part['Headers'] as Map<String, dynamic>)['Content-Type'] as List?) ?? const [];
            if (ctHeader.any((c) => c.toString().contains('text/plain'))) {
              final rawB64 = (part['Body'] as String).replaceAll('\r\n', '').replaceAll('\n', '');
              return utf8.decode(base64.decode(rawB64));
            }
          }
        }
      }
    }
    await Future.delayed(const Duration(milliseconds: 500));
  }
  return null;
}

String? _firstUrl(String text) => RegExp(r'https?://\S+').firstMatch(text)?.group(0);

void main() async {
  const soPath = 'native/barechat_core/target/debug/libbarechat_core.so';
  if (!File(soPath).existsSync()) {
    print('FAIL  libbarechat_core.so not built');
    exit(1);
  }
  final lib = DynamicLibrary.open(soPath);
  final init = lib.lookupFunction<_InitN, _InitD>('barechat_init');
  final destroy = lib.lookupFunction<_DestroyN, _DestroyD>('barechat_destroy');
  final login = lib.lookupFunction<_LoginN, _LoginD>('barechat_login');
  final register = lib.lookupFunction<_LoginN, _LoginD>('barechat_register');
  final authPoll = lib.lookupFunction<_AuthPollN, _AuthPollD>('barechat_auth_poll');
  final jobPoll = lib.lookupFunction<_JobPollN, _JobPollD>('barechat_job_poll');
  final freeStr = lib.lookupFunction<_FreeN, _FreeD>('barechat_free_string');
  final isLoggedIn = lib.lookupFunction<_IsLoggedInN, _IsLoggedInD>('barechat_is_logged_in');
  final userId = lib.lookupFunction<_UserIdN, _UserIdD>('barechat_user_id');
  final loginWithToken = lib.lookupFunction<_HandleStrStrI32N, _HandleStrStrI32D>('barechat_login_with_token');
  final registerWithAuth = lib.lookupFunction<_Handle4StrI32N, _Handle4StrI32D>('barechat_register_with_auth');
  final _requestRegTokenEmailRaw = lib.lookupFunction<_RequestRegTokenEmailRawN, _RequestRegTokenEmailRawD>('barechat_request_registration_token_email');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _requestRegTokenEmailOp = 'reg_token_email'.toNativeUtf8();
  int requestRegTokenEmail(Pointer<Void> a0, Pointer<Utf8> a1, Pointer<Utf8> a2, int a3) => _requestRegTokenEmailRaw(a0, a1, a2, a3, _requestRegTokenEmailOp);
  final _requestPasswordResetRaw = lib.lookupFunction<_RequestPasswordResetRawN, _RequestPasswordResetRawD>('barechat_request_password_reset');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _requestPasswordResetOp = 'request_password_reset'.toNativeUtf8();
  int requestPasswordReset(Pointer<Void> a0, Pointer<Utf8> a1, Pointer<Utf8> a2) => _requestPasswordResetRaw(a0, a1, a2, _requestPasswordResetOp);
  final confirmPasswordReset = lib.lookupFunction<_Handle4StrI32N, _Handle4StrI32D>('barechat_confirm_password_reset');
  final sync = lib.lookupFunction<_SyncN, _SyncD>('barechat_sync');
  final deactivateUiaInfo = lib.lookupFunction<_UserIdN, _UserIdD>('barechat_deactivate_account_uia_info');
  final deactivateWithAuth = lib.lookupFunction<_HandleStrI32N, _HandleStrI32D>('barechat_deactivate_account_with_auth');

  // ── Part A: REQ-AUTH-001/009/017 — real OIDC login completion ──
  // The browser+IdP portion (this environment has no headless browser) was
  // driven separately by scripts/authtest/drive_oidc_login.py against the
  // real Dex+Synapse containers in scripts/authtest/docker-compose.yml,
  // ending with the real `im.barechat://login-callback?loginToken=...`
  // redirect Synapse itself produced. From here on, everything is
  // BareChat's own unmodified Rust code, exactly as login.dart's
  // _handleSsoCallback calls it.
  if (_oidcToken == null) {
    print('SKIP  OIDC live login-token exchange — set E2E_OIDC_LOGIN_TOKEN to '
        'a token minted by scripts/authtest/drive_oidc_login.py (run it '
        'immediately before this: login tokens are single-use/short-lived)');
  } else {
    final c = init(nullptr, nullptr);
    final rc = loginWithToken(c, _s(_oidcHs), _s(_oidcToken!));
  // covers: REQ-AUTH-001
    check('barechat_login_with_token starts', rc == 0, 'rc=$rc');
    final authResult = await _await(c, authPoll, freeStr);
    // covers: REQ-AUTH-017
    check('login_with_token completes against a REAL Dex-issued SSO token and succeeds',
        authResult.contains('ok'), authResult);
    check('resulting session reports logged in', isLoggedIn(c) == 1);
    final uidPtr = userId(c);
    final uid = uidPtr.toDartString();
    freeStr(uidPtr);
    check('user id is the real account Dex/Synapse mapped this login to (@testuser:localhost)',
        uid == '@testuser:localhost', 'got="$uid"');
    // REQ-AUTH-001's own verify clause asks for "logged in and syncing
    // messages" specifically, not just a valid session — one real sync
    // round trip against the live server closes that.
    final syncPtr = sync(c, nullptr);
    final syncStr = syncPtr.toDartString();
    freeStr(syncPtr);
    check('the resulting SSO session can actually sync against the real server',
        !syncStr.contains('"error"'), syncStr.length > 300 ? '${syncStr.substring(0, 300)}...' : syncStr);

    // REQ-AUTH-006's own remaining gap, specifically: for a genuine
    // SSO-only account (this Dex-provisioned @testuser has no password at
    // all), does the real homeserver's UIA challenge for deactivation
    // actually name m.login.sso — not m.login.password — and does
    // BareChat's generic-Fallback deactivation path the app already ships
    // (user_settings.dart's _deleteAccountWithSsoFallback) genuinely
    // complete against it? Uses the same still-open, still-logged-in
    // session from the SSO login above.
    final infoPtr = deactivateUiaInfo(c);
    final infoJson = infoPtr.toDartString();
    freeStr(infoPtr);
    check('the real server requires UIA to deactivate this account (not an immediate ok)',
        !infoJson.contains('"ok":true'), infoJson);
    final infoData = jsonDecode(infoJson) as Map<String, dynamic>;
    final deactSession = infoData['session']?.toString();
    final flows = (infoData['flows'] as List?) ?? const [];
    final namesSso = flows.any((f) => (f as List).any((s) => s.toString() == 'm.login.sso'));
    final namesPassword = flows.any((f) => (f as List).any((s) => s.toString() == 'm.login.password'));
    check('the UIA challenge names m.login.sso for this SSO-only account, not m.login.password',
        namesSso && !namesPassword, infoJson);

    if (deactSession != null) {
      // The generic Fallback mechanism (spec) requires the stage to
      // actually be completed server-side before a bare `{"session":...}`
      // acknowledgement is accepted — for m.login.sso specifically, that
      // means re-running the same Dex login dance against
      // `/_matrix/client/v3/auth/m.login.sso/fallback/web?session=...`
      // (exactly the URL login.dart's _deleteAccountWithSsoFallback
      // opens in a real browser), which this environment has no headless
      // browser to click through interactively — so shell out to the same
      // driver script used for the fresh-login case above, in its
      // `--uia-session` mode.
      print('   driving the SSO re-auth fallback for deactivation session $deactSession...');
      final driveResult = await Process.run('python3', [
        'scripts/authtest/drive_oidc_login.py',
        '--uia-session', deactSession,
        '--hs', _oidcHs,
        '--username', 'testuser@example.com',
        '--password', 'password',
      ]);
      check('driving the m.login.sso UIA fallback (real Dex re-login) succeeds',
          driveResult.exitCode == 0 && (driveResult.stdout as String).contains('UIA_SSO_STAGE_CONFIRMED'),
          'exit=${driveResult.exitCode} stderr=${driveResult.stderr}');

      final authJson = jsonEncode({'session': deactSession});
      final rc2 = deactivateWithAuth(c, _s(authJson));
      check('barechat_deactivate_account_with_auth (bare Fallback ack) succeeds now that the real server has recorded the completed m.login.sso stage',
          rc2 == 0, 'rc=$rc2');

      // Deactivation must invalidate the access token server-side per spec
      // — prove it actually did, on the real server, rather than trusting
      // the rc==0 alone: the exact same still-cached session/access token
      // making another authenticated call should now be rejected.
      final postSyncPtr = sync(c, nullptr);
      final postSyncStr = postSyncPtr.toDartString();
      freeStr(postSyncPtr);
      check('the account is genuinely deactivated server-side: the same access token is now rejected',
          postSyncStr.contains('error'), postSyncStr);
    }
    destroy(c);
  }

  // ── Part B: REQ-AUTH-005 — real email registration verification ──
  {
    final c = init(nullptr, nullptr);
    final ts = DateTime.now().millisecondsSinceEpoch;
    final freshUser = 'e2e_authtest_reg_$ts';
    final freshEmail = '$freshUser@example.test';
    const pass = 'TestPassw0rd!42';

    final rc = register(c, _s(_emailHs), _s(freshUser), _s(pass));
  // covers: REQ-AUTH-005
    check('barechat_register starts', rc == 0, 'rc=$rc');
    final firstResult = await _await(c, authPoll, freeStr);
    check('this real 3pid-required server demands m.login.email.identity (registrations_require_3pid: [email])',
        _uiaNamesStage(firstResult, 'm.login.email.identity'), firstResult);
    final session = _extractUiaSession(firstResult);
    check('a UIA session id was returned to resume registration with', session != null && session.isNotEmpty, firstResult);

    final opC = _s('reg_token_email');
    final tokenJson = await _awaitJobRetrying(
      c, () => requestRegTokenEmail(c, _s(_emailHs), _s(freshEmail), 1), (h) => jobPoll(h, opC), freeStr,
    );
    malloc.free(opC);
    check('request reaches the real server and succeeds now that SMTP/MailHog is configured (not "disabled")',
        !tokenJson.contains('error'), tokenJson);
    final tokenData = jsonDecode(tokenJson) as Map<String, dynamic>;
    final sid = tokenData['sid']?.toString() ?? '';
    final clientSecret = tokenData['client_secret']?.toString() ?? '';

    final body = await _fetchEmailBody(freshEmail, 'Validate your email');
    check('a real verification email actually arrived in MailHog', body != null, 'no email found for $freshEmail');
    final link = body == null ? null : _firstUrl(body);
    check('the email contains a verification link', link != null, body ?? '');

    if (link != null && session != null) {
      final clickResp = await http.get(Uri.parse(link));
      check('clicking the emailed verification link succeeds (real GET, real 200)',
          clickResp.statusCode == 200, 'status=${clickResp.statusCode}');

      final authJson = jsonEncode({
        'type': 'm.login.email.identity',
        'threepid_creds': {'sid': sid, 'client_secret': clientSecret},
        'session': session,
      });
      final rc3 = registerWithAuth(c, _s(_emailHs), _s(freshUser), _s(pass), _s(authJson));
      check('barechat_register_with_auth starts', rc3 == 0, 'rc=$rc3');
      final finalResult = await _await(c, authPoll, freeStr);
      check('registration completes for real now that the 3pid is genuinely validated via the clicked link',
          finalResult.contains('ok'), finalResult);
      check('the new account is logged in', isLoggedIn(c) == 1);
      final uidPtr = userId(c);
      final uid = uidPtr.toDartString();
      freeStr(uidPtr);
      check('user id matches the account just registered', uid == '@$freshUser:localhost', 'got="$uid"');

      // REQ-AUTH-005's own verify clause: "...verify the account is
      // created, password login works, and the account is automatically
      // syncing" — the registration session above proves account creation,
      // but not independently that the password itself works, nor that
      // syncing actually succeeds. Close both explicitly.
      final regSyncPtr = sync(c, nullptr);
      final regSyncStr = regSyncPtr.toDartString();
      freeStr(regSyncPtr);
      check('the freshly registered account is automatically syncing against the real server',
          !regSyncStr.contains('"error"'), regSyncStr.length > 300 ? '${regSyncStr.substring(0, 300)}...' : regSyncStr);

      final c1b = init(nullptr, nullptr);
      final rcLogin = login(c1b, _s(_emailHs), _s(freshUser), _s(pass));
      check('barechat_login starts (independently verifying the registered password)', rcLogin == 0, 'rc=$rcLogin');
      final loginCheck = await _await(c1b, authPoll, freeStr);
      check('password login with the exact credentials just registered succeeds against the real server',
          loginCheck.contains('ok'), loginCheck);
      destroy(c1b);
    }
    destroy(c);

    // ── Part C: REQ-AUTH-007 — real password-reset-via-email, against the
    // account Part B just created for real. ──
    final c2 = init(nullptr, nullptr);
    final opC2 = _s('request_password_reset');
    final resetJson = await _awaitJobRetrying(
      c2, () => requestPasswordReset(c2, _s(_emailHs), _s(freshEmail)), (h) => jobPoll(h, opC2), freeStr,
    );
    malloc.free(opC2);
  // covers: REQ-AUTH-007
    check('request reaches the real server and succeeds', !resetJson.contains('error'), resetJson);
    final resetData = jsonDecode(resetJson) as Map<String, dynamic>;
    final resetSid = resetData['sid']?.toString() ?? '';
    final resetSecret = resetData['client_secret']?.toString() ?? '';

    final resetBody = await _fetchEmailBody(freshEmail, 'Password reset');
    check('a real password-reset email actually arrived in MailHog', resetBody != null, 'no email found for $freshEmail');
    final resetLink = resetBody == null ? null : _firstUrl(resetBody);
    check('the email contains a reset confirmation link', resetLink != null, resetBody ?? '');

    if (resetLink != null) {
      // Synapse's password-reset link lands on a "click again to confirm"
      // page (a deliberate extra step so email-preview bots that
      // auto-fetch links can't silently trigger a real reset) — GET it,
      // then POST the same sid/token/client_secret back to actually
      // validate the session, exactly as a user clicking the button on
      // that page would.
      final uri = Uri.parse(resetLink);
      final getResp = await http.get(uri);
      check('GETting the reset link renders the real confirmation page', getResp.statusCode == 200, 'status=${getResp.statusCode}');
      final postResp = await http.post(uri, body: {
        'sid': uri.queryParameters['sid'] ?? '',
        'token': uri.queryParameters['token'] ?? '',
        'client_secret': uri.queryParameters['client_secret'] ?? '',
      });
      check('POSTing the confirmation form actually validates the reset session',
          postResp.statusCode == 200, 'status=${postResp.statusCode}');

      const newPass = 'BrandNewPassw0rd!99';
      final rc5 = confirmPasswordReset(c2, _s(_emailHs), _s(resetSid), _s(resetSecret), _s(newPass));
      check('barechat_confirm_password_reset succeeds against the real, validated UIA session', rc5 == 0, 'rc=$rc5');

      final c3 = init(nullptr, nullptr);
      final rc6 = login(c3, _s(_emailHs), _s(freshUser), _s(newPass));
      check('barechat_login starts (verifying the new password)', rc6 == 0, 'rc=$rc6');
      final loginResult = await _await(c3, authPoll, freeStr);
      check('logging in with the newly reset password succeeds against the real server',
          loginResult.contains('ok'), loginResult);
      destroy(c3);
    }
    destroy(c2);
  }

  print('');
  print(_failures == 0 ? 'ALL CHECKS PASSED (or cleanly skipped)' : '$_failures CHECK(S) FAILED');
  exit(_failures == 0 ? 0 : 1);
}

// REQ-ROOM-045: raw bindings with the trailing job-slot-name argument.
typedef _RequestRegTokenEmailRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Int32, Pointer<Utf8>);
typedef _RequestRegTokenEmailRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, int, Pointer<Utf8>);
typedef _RequestPasswordResetRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _RequestPasswordResetRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
