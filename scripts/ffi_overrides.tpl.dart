// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_FFI_OVERRIDES_TPL
// purpose: Hand-written MatrixBackend overrides spliced into the generated backend.
// Hand-written MatrixBackend implementations. Spliced verbatim by
// scripts/gen_ffi.py at the __AUTO_METHODS__ marker.
// EDIT THIS FILE (not gen_ffi.py) when adding a manual override.
// ---- Higher-level interface methods ----
  late final int Function(Pointer<Void>) _sessionEndedFn = _lib!
      .lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>(
          'barechat_session_ended');

  /// purpose: True once the core has seen the server end this session
  ///   (token revoked or device removed); the router signs the user out.
  @override
  bool get sessionEnded =>
      _available && _handle != nullptr && _sessionEndedFn(_handle) != 0;

  /// purpose: Core log lines newer than [afterSeq] from the native ring
  ///   buffer, oldest first; empty when the library predates the ring or
  ///   the call fails. Debug log overlay only.
  List<CoreLogLine> pollCoreLog(int afterSeq) {
    if (!_available || _lib == null) return const [];
    try {
      final fn = _lib!.lookupFunction<Pointer<Utf8> Function(Uint64),
          Pointer<Utf8> Function(int)>('barechat_log_since');
      final ptr = fn(afterSeq);
      if (ptr == nullptr) return const [];
      try {
        final j = jsonDecode(ptr.toDartString()) as Map<String, dynamic>;
        return [
          for (final l in (j['lines'] as List))
            CoreLogLine((l['seq'] as num).toInt(), l['text'] as String),
        ];
      } finally {
        _freeString(ptr);
      }
    } catch (_) {
      return const [];
    }
  }

  // ---- Higher-level interface methods ----

  @override
  bool get isLoggedIn {
    if (!_available || _handle == nullptr) return false;
    return _isLoggedIn(_handle) != 0;
  }

  @override
  String? get userId {
    if (!_available || _handle == nullptr) return null;
    final ptr = _userId(_handle);
    if (ptr == nullptr) return null;
    return _fromUtf8(ptr);
  }

  @override
  Future<void> init({String? dbPath, String? storeKey}) async {
    _check();
    final path = dbPath?.toNativeUtf8(allocator: malloc) ?? nullptr;
    // Empty string, not nullptr, is the "no encryption" signal the Rust side
    // documents — decode_store_key treats both the same, but passing the
    // string keeps the two arguments symmetrical.
    final key = (storeKey ?? '').toNativeUtf8(allocator: malloc);
    try {
      _handle = _init(path, key);
    } finally {
      // The Rust side copies both out of these buffers before returning
      // (cstr + to_owned), so freeing here is safe and avoids leaking one
      // allocation per init — this runs again on every account switch.
      if (path != nullptr) malloc.free(path);
      malloc.free(key);
    }
  }

  @override
  Future<BCStoreState> storeState(String dbPath) async {
    _check();
    final path = dbPath.toNativeUtf8(allocator: malloc);
    try {
      final json = _fromUtf8(_storeState(path));
      return BCStoreState.fromJson(jsonDecode(json) as Map<String, dynamic>);
    } finally {
      malloc.free(path);
    }
  }

  @override
  Future<BCSyncResult> sync({String? since}) async {
    _check();
    final s = since != null ? _toUtf8(since) : nullptr;
    final ptr = _sync(_handle, s);
    if (s != nullptr) malloc.free(s);
    final json = _fromUtf8(ptr);
    final data = decodeCoreJson(json) as Map<String, dynamic>;
    final rooms = (data['rooms'] as List?)?.map((r) => BCRoom.fromJson(r as Map<String, dynamic>)).toList() ?? [];
    return BCSyncResult(data['next_batch'] as String, rooms: rooms);
  }

  @override
  Future<void> login(String homeserver, String user, String password) async {
    _check();
    final h = _toUtf8(homeserver); final u = _toUtf8(user); final p = _toUtf8(password);
    try {
      final start = _login(_handle, h, u, p);
      if (start != 0) throw Exception(_lastFfiError('Login'));
    } finally { malloc.free(h); malloc.free(u); malloc.free(p); }
    await _awaitAuth('Login');
  }

  @override
  Future<void> register(String homeserver, String user, String password, {String? displayName}) async {
    _check();
    final h = _toUtf8(homeserver); final u = _toUtf8(user); final p = _toUtf8(password);
    try {
      final start = _register(_handle, h, u, p);
      if (start != 0) throw Exception(_lastFfiError('Register'));
    } finally { malloc.free(h); malloc.free(u); malloc.free(p); }
    try {
      await _awaitAuth('Register');
    } catch (e) { _throwRegisterUia(e); }
    if (displayName != null) await setDisplayName(displayName);
  }

  @override
  Future<void> registerWithAuth(String homeserver, String user, String password, Map<String, dynamic> authData) async {
    _check();
    final h = _toUtf8(homeserver); final u = _toUtf8(user); final p = _toUtf8(password);
    final a = _toUtf8(jsonEncode(authData));
    try {
      final start = _registerWithAuth(_handle, h, u, p, a);
      if (start != 0) throw Exception(_lastFfiError('Register'));
    } finally { malloc.free(h); malloc.free(u); malloc.free(p); malloc.free(a); }
    try {
      await _awaitAuth('Register');
    } catch (e) { _throwRegisterUia(e); }
  }

  /// Poll the background login/register task until it lands a ready Client on
  /// the handle. UI never blocks — the network call runs on the Rust tokio pool.
  Future<void> _awaitAuth(String action) async {
    await pollUntilSettled(
      () async {
        final ptr = _authPoll(_handle);
        return jsonDecode(_fromUtf8(ptr)) as Map<String, dynamic>;
      },
      action,
    );
  }

  /// Recognizes the `REGISTER_UIA_REQUIRED:<json>` sentinel a failed
  /// register()/registerWithAuth() call embeds in its error message (see
  /// native/barechat_core/src/lib.rs) and rethrows it as a
  /// [RegisterUiaRequiredException] the UI can act on — REQ-AUTH-025/027/009.
  /// Rethrows [e] unchanged if it isn't that sentinel.
  Never _throwRegisterUia(Object e) {
    const marker = 'REGISTER_UIA_REQUIRED:';
    final msg = e.toString();
    final idx = msg.indexOf(marker);
    if (idx == -1) throw e;
    final payload = jsonDecode(msg.substring(idx + marker.length)) as Map<String, dynamic>;
    throw RegisterUiaRequiredException(
      session: payload['session']?.toString() ?? '',
      flows: ((payload['flows'] as List?) ?? const [])
          .map((f) => (f as List).map((s) => s.toString()).toList())
          .toList(),
      completed: ((payload['completed'] as List?) ?? const []).map((s) => s.toString()).toList(),
      params: payload['params'] as Map<String, dynamic>?,
      serverError: payload['error'] as String?,
    );
  }

  @override
  Future<void> logout() async {
    _check();
    _logout(_handle);
  }

  @override
  Future<String> getOwnDisplayName() async {
    _check();
    final raw = await _ownProfileFieldOffIsolate(_kOwnProfileDisplayName, _handle);
    final name = raw[0];
    final err = _ownProfileError('getOwnDisplayName', raw[1]);
    // An empty result only means "no name set" — throw only if Rust recorded a real error.
    if (name.isEmpty && err != 'getOwnDisplayName failed') throw Exception(err);
    return name;
  }
  @override
  Future<String> getOwnAvatarUrl() async {
    _check();
    final raw = await _ownProfileFieldOffIsolate(_kOwnProfileAvatarUrl, _handle);
    final url = raw[0];
    final err = _ownProfileError('getOwnAvatarUrl', raw[1]);
    if (url.isEmpty && err != 'getOwnAvatarUrl failed') throw Exception(err);
    return url;
  }
  /// Which own-profile field a background read should ask the core for.
  static const int _kOwnProfileDisplayName = 0;
  static const int _kOwnProfileAvatarUrl = 1;
  /// Reads one own-profile field on a BACKGROUND isolate and answers
  /// `[value, rawRustError]`.
  ///
  /// Both of these used to run their FFI on whichever isolate asked — in
  /// practice the UI isolate. The FFI is synchronous over a network-backed
  /// client, so a server that stalls holds the caller for as long as the
  /// core's own request timeout (30 s, `DEFAULT_REQUEST_TIMEOUT` in the
  /// vendored SDK), and not one frame renders in between: no input, no
  /// scroll, no spinner. Declaring the wrapper `async` never changed that —
  /// `async` shapes the Dart side only, the call itself still ran inline on
  /// the calling isolate. Two such reads in a row are what made a slow or
  /// dead homeserver look like a frozen app. Off the isolate the UI keeps
  /// its frames and the answer arrives whenever the server produces it.
  Future<List<String>> _ownProfileFieldOffIsolate(
          int which, Pointer<Void> handle) async {
    return _guardedOffIsolate(
        () => Isolate.run(() => _ownProfileFieldInIsolate(which, handle.address)));
  }
  /// Runs a background FFI read under the dispose guard: a [dispose] that
  /// arrives while it is inside the core waits for it (see
  /// [_ownProfileReadsInFlight]).
  Future<T> _guardedOffIsolate<T>(Future<T> Function() run) async {
    _ownProfileReadsInFlight++;
    try {
      return await run();
    } finally {
      if (--_ownProfileReadsInFlight == 0 && _disposeDeferred) {
        _disposeDeferred = false;
        if (!_destroyed) {
          _destroyed = true;
          _destroy(_handle);
          _handle = nullptr;
        }
      }
    }
  }
  /// A core call of the shape `String f(handle)` on a short-lived isolate, under
  /// the dispose guard, timed as `bg:<name>` (see [PerfTrace.background]).
  /// Returns the JSON text, '' when the core answered nothing.
  Future<String> _stringCallOffUi(String symbol) {
    final address = _handle.address;
    return PerfTrace.background(
      symbol.replaceFirst('barechat_', ''),
      () => _guardedOffIsolate(() => _stringCallIsolate(symbol, address)),
    );
  }
  /// Static on purpose. A closure handed to [Isolate.run] is sent to the new
  /// isolate together with every scope it was created in; created inside the
  /// closure of [_stringCallOffUi] (which uses `this`) it would carry this
  /// whole backend, and with it the [DynamicLibrary], which cannot cross an
  /// isolate boundary: the call then failed at once with "Illegal argument in
  /// isolate message", before touching the core. Here only [symbol] and the
  /// handle's address are in scope.
  static Future<String> _stringCallIsolate(String symbol, int address) =>
      Isolate.run(() => _stringCallInIsolate(symbol, address));
  /// The body of [_stringCallOffUi]. Like [_ownProfileFieldInIsolate] it
  /// resolves the library on its own isolate and takes the handle as an address.
  static String _stringCallInIsolate(String symbol, int handleAddress) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final freeString =
        lib.lookupFunction<_FreeStringC, _FreeStringDart>('barechat_free_string');
    final ptr = lib.lookupFunction<Pointer<Utf8> Function(Pointer<Void>),
        Pointer<Utf8> Function(Pointer<Void>)>(symbol)(
            Pointer<Void>.fromAddress(handleAddress));
    if (ptr == nullptr) return '';
    final s = ptr.toDartString();
    freeString(ptr);
    return s;
  }
  /// How many background reads are inside the core right now, and whether a
  /// [dispose] arrived while they were.
  ///
  /// Before these reads moved off this isolate, [dispose] could not race
  /// them: the call ran inline, so nothing else on this isolate — [dispose]
  /// included — could run until it returned. Off the isolate it can, and
  /// destroying the client underneath a call that is inside it is a
  /// use-after-free in Rust, not a caught Dart error. So a [dispose] that
  /// arrives first is held back until the last read lands, and the destroy
  /// happens then instead. [dispose] cannot await (the interface returns
  /// void), so this defers rather than reports.
  int _ownProfileReadsInFlight = 0;
  bool _disposeDeferred = false;
  /// REQ-FFI-001: guards against double _destroy(_handle) — the logout flow
  /// (wipeStore→dispose) and the deferred profile-read path can both race
  /// toward the same call. Once destroyed, _handle is nulled so no subsequent
  /// FFI call touches freed memory.
  ///
  /// It lives HERE, in the template, because this file is the source the
  /// generator splices: a guard added straight to the generated
  /// rust_sdk_backend.dart is silently dropped by the next
  /// `gen_ffi.py` run, which is exactly how the drift gate went red — and
  /// what the documented "fix" command would have done is revert the fix.
  bool _destroyed = false;
  /// The body of that read. It runs on a fresh isolate, so it re-resolves the
  /// library there rather than sending a [DynamicLibrary] across the
  /// boundary; the handle crosses as a plain address, which is all the core's
  /// opaque pointer needs to be usable from any isolate of this process.
  static List<String> _ownProfileFieldInIsolate(int which, int handleAddress) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final freeString =
        lib.lookupFunction<_FreeStringC, _FreeStringDart>('barechat_free_string');
    final lastError =
        lib.lookupFunction<_LastErrorC, _LastErrorDart>('barechat_last_error');
    final handle = Pointer<Void>.fromAddress(handleAddress);
    final call =
        which == _kOwnProfileAvatarUrl
            ? lib.lookupFunction<_GetOwnAvatarUrlC, _GetOwnAvatarUrlDart>(
                'barechat_get_own_avatar_url')
            : lib.lookupFunction<_GetOwnDisplayNameC, _GetOwnDisplayNameDart>(
                'barechat_get_own_display_name');
    String take(Pointer<Utf8> ptr) {
      if (ptr == nullptr) return '';
      final s = ptr.toDartString();
      freeString(ptr);
      return s;
    }
    final value = take(call(handle));
    var error = '';
    try {
      // Same best-effort contract as _lastFfiError: a failure here costs the
      // detail of the message, never the answer itself.
      error = take(lastError(handle));
    } catch (_) {}
    return [value, error];
  }
  /// [_lastFfiError] for an error string the background isolate has already
  /// read: same wording, without the FFI call this class no longer makes here.
  String _ownProfileError(String action, String raw) =>
      raw.isEmpty ? '$action failed' : '$action failed: $raw';
  /// [init] without blocking the UI isolate. `barechat_init` is a synchronous
  /// native call that opens the store and restores the session; for an
  /// account whose server is unreachable it can hold the calling isolate for
  /// tens of seconds, and called on the UI isolate that froze a login in
  /// progress. Here it runs on a short-lived isolate and only the handle's
  /// address comes back (same contract as [_guardedOffIsolate]'s readers).
  /// Same arguments and same resulting state as [init].
  Future<void> initOffUi({String? dbPath, String? storeKey}) async {
    _check();
    final address = await _initIsolate(dbPath, storeKey ?? '');
    if (_destroyed) {
      // Disposed while the core was opening: free what it just made.
      if (address != 0) _destroy(Pointer<Void>.fromAddress(address));
      return;
    }
    _handle = Pointer<Void>.fromAddress(address);
  }
  /// Static on purpose, for the reason given at [_stringCallIsolate]: only the
  /// two strings are in scope, never this backend or its [DynamicLibrary].
  static Future<int> _initIsolate(String? dbPath, String key) =>
      Isolate.run(() => _initInIsolate(dbPath, key));
  static int _initInIsolate(String? dbPath, String key) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final init = lib.lookupFunction<_InitC, _InitDart>('barechat_init');
    final path = dbPath?.toNativeUtf8(allocator: malloc) ?? nullptr;
    final k = key.toNativeUtf8(allocator: malloc);
    try {
      return init(path, k).address;
    } finally {
      if (path != nullptr) malloc.free(path);
      malloc.free(k);
    }
  }
  @override Future<List<BCDevice>> getDevices(String userId) async {
    _check(); final u = _toUtf8(userId);
    try { final ptr = _getDevices(_handle, u); final json = _fromUtf8(ptr); final data = decodeCoreJson(json);
      if (data is List) return data.map((d) => BCDevice.fromJson(d as Map<String, dynamic>)).toList();
      return [];
    } finally { malloc.free(u); }
  }
  @override Future<void> verifyDevice(String userId, String deviceId) async {
    _check(); final u = _toUtf8(userId); final d = _toUtf8(deviceId);
    try { final result = _verifyDevice(_handle, u, d); if (result != 0) throw Exception('Verification failed'); }
    finally { malloc.free(u); malloc.free(d); }
  }
  @override Future<String> getSsoUrl(String homeserver, String redirectUrl) async {
    _check(); final h = _toUtf8(homeserver); final u = _toUtf8(redirectUrl);
    try { final ptr = _getSsoUrl(_handle, h, u); final s = _fromUtf8(ptr);
      if (s.contains('error')) throw Exception(s); return s; }
    finally { malloc.free(h); malloc.free(u); }
  }
  @override Future<void> loginWithToken(String homeserver, String loginToken) async {
    _check(); final h = _toUtf8(homeserver); final t = _toUtf8(loginToken);
    try {
      final start = _loginWithToken(_handle, h, t);
      if (start != 0) throw Exception(_lastFfiError('Login'));
    } finally { malloc.free(h); malloc.free(t); }
    await _awaitAuth('Login');
  }
  @override Future<void> loginWithAccessToken(String homeserver, String userId, String deviceId, String accessToken) async {
    _check(); final h = _toUtf8(homeserver); final u = _toUtf8(userId); final d = _toUtf8(deviceId); final t = _toUtf8(accessToken);
    try {
      final start = _loginWithAccessToken(_handle, h, u, d, t);
      if (start != 0) throw Exception(_lastFfiError('Login'));
    } finally { malloc.free(h); malloc.free(u); malloc.free(d); malloc.free(t); }
    await _awaitAuth('Login');
  }
  @override Future<String> discoverHomeserver(String input) async {
    _check(); final i = _toUtf8(input);
    try {
      final start = _discoverHomeserver(_handle, i);
      if (start != 0) throw Exception(_lastFfiError('Discover homeserver'));
    } finally { malloc.free(i); }
    final data = await _awaitJob('discover_homeserver', action: 'Discover homeserver');
    return data['homeserver']?.toString() ?? '';
  }
  @override Future<Map<String, String>> requestPasswordReset(String homeserver, String email) async {
    _check(); final h = _toUtf8(homeserver); final e = _toUtf8(email);
    try {
      final start = _requestPasswordReset(_handle, h, e);
      if (start != 0) throw Exception(_lastFfiError('Request password reset'));
    } finally { malloc.free(h); malloc.free(e); }
    final data = await _awaitJob('request_password_reset', action: 'Request password reset');
    return {'sid': data['sid']?.toString() ?? '', 'client_secret': data['client_secret']?.toString() ?? ''};
  }
  @override Future<Map<String, String>> resendPasswordReset(String homeserver, String email, String clientSecret, int sendAttempt) async {
    _check(); final h = _toUtf8(homeserver); final e = _toUtf8(email); final c = _toUtf8(clientSecret);
    try {
      final start = _resendPasswordReset(_handle, h, e, c, sendAttempt);
      if (start != 0) throw Exception(_lastFfiError('Resend password reset'));
    } finally { malloc.free(h); malloc.free(e); malloc.free(c); }
    final data = await _awaitJob('request_password_reset', action: 'Resend password reset');
    return {'sid': data['sid']?.toString() ?? '', 'client_secret': data['client_secret']?.toString() ?? ''};
  }
  @override Future<void> confirmPasswordReset(String homeserver, String sid, String clientSecret, String newPassword) async {
    _check(); final h = _toUtf8(homeserver); final s = _toUtf8(sid); final c = _toUtf8(clientSecret); final p = _toUtf8(newPassword);
    try {
      final result = _confirmPasswordReset(_handle, h, s, c, p);
      if (result != 0) throw Exception(_lastFfiError('Confirm password reset'));
    } finally { malloc.free(h); malloc.free(s); malloc.free(c); malloc.free(p); }
  }
  @override Future<Map<String, String>> requestRegistrationTokenEmail(String homeserver, String email, int sendAttempt) async {
    _check(); final h = _toUtf8(homeserver); final e = _toUtf8(email);
    try {
      final start = _requestRegistrationTokenEmail(_handle, h, e, sendAttempt);
      if (start != 0) throw Exception(_lastFfiError('Request registration code'));
    } finally { malloc.free(h); malloc.free(e); }
    final data = await _awaitJob('reg_token_email', action: 'Request registration code');
    return {
      'sid': data['sid']?.toString() ?? '',
      'client_secret': data['client_secret']?.toString() ?? '',
      'submit_url': data['submit_url']?.toString() ?? '',
    };
  }
  @override Future<Map<String, String>> requestRegistrationTokenMsisdn(String homeserver, String country, String phoneNumber, int sendAttempt) async {
    _check(); final h = _toUtf8(homeserver); final c = _toUtf8(country); final p = _toUtf8(phoneNumber);
    try {
      final start = _requestRegistrationTokenMsisdn(_handle, h, c, p, sendAttempt);
      if (start != 0) throw Exception(_lastFfiError('Request registration code'));
    } finally { malloc.free(h); malloc.free(c); malloc.free(p); }
    final data = await _awaitJob('reg_token_msisdn', action: 'Request registration code');
    return {
      'sid': data['sid']?.toString() ?? '',
      'client_secret': data['client_secret']?.toString() ?? '',
      'submit_url': data['submit_url']?.toString() ?? '',
    };
  }
  /// REQ-AUTH-025: submit a received SMS/email verification code to whatever
  /// `submit_url` the two methods above returned (empty string = server
  /// didn't need one — see native/barechat_core/src/lib.rs's
  /// submit_verification_token doc comment). Synchronous (not job-polled):
  /// a single plain HTTP round trip, same shape as [confirmPasswordReset].
  @override Future<void> submitVerificationToken(String submitUrl, String sid, String clientSecret, String token) async {
    _check(); final u = _toUtf8(submitUrl); final s = _toUtf8(sid); final c = _toUtf8(clientSecret); final t = _toUtf8(token);
    try {
      final result = _submitVerificationToken(_handle, u, s, c, t);
      if (result != 0) throw Exception(_lastFfiError('Verify code'));
    } finally { malloc.free(u); malloc.free(s); malloc.free(c); malloc.free(t); }
  }
  @override Future<Map<String, dynamic>> crossSigningStatus() async {
    _check(); final ptr = _crossSigningStatus(_handle); final json = _fromUtf8(ptr); return decodeCoreJson(json) as Map<String, dynamic>;
  }
  @override Future<String> backupState() async {
    _check(); final ptr = _backupState(_handle); return _fromUtf8(ptr);
  }
  @override Future<void> enableBackup() async {
    _check(); final result = _enableBackup(_handle); if (result != 0) throw Exception('Backup enable failed');
  }
@override Future<void> knockRoom(String roomIdOrAlias, {String? reason}) async {
    _check();
    final address = _handle.address;
    final res = await _guardedOffIsolate(
        () => _knockIsolate(address, roomIdOrAlias, reason ?? ''));
    if (res != 0) throw Exception('Knock failed');
  }

  /// Sends the knock to the server inside `block_on`; off the UI isolate like
  /// [_getEventIsolate], through static helpers only.
  static Future<int> _knockIsolate(int address, String room, String reason) =>
      Isolate.run(() => _knockInIsolate(address, room, reason));

  static int _knockInIsolate(int handleAddress, String room, String reason) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final call = lib.lookupFunction<_KnockC, _KnockDart>('barechat_knock');
    final r = room.toNativeUtf8(allocator: malloc);
    final rs = reason.toNativeUtf8(allocator: malloc);
    try {
      return call(Pointer<Void>.fromAddress(handleAddress), r, rs);
    } finally {
      malloc.free(r);
      malloc.free(rs);
    }
  }
  @override Future<void> forget(String roomId) { _check(); final r = _toUtf8(roomId); try { final res = _forget(_handle, r); if (res != 0) throw Exception(_lastFfiError('Forget')); } finally { malloc.free(r); } return Future.value(); }
@override Future<void> reportContent(String roomId, String eventId, {String? reason}) async {
    _check();
    final address = _handle.address;
    final res = await _guardedOffIsolate(
        () => _reportContentIsolate(address, roomId, eventId, reason ?? ''));
    if (res != 0) throw Exception('Report failed');
  }

  /// The report goes to the server inside `block_on`; off the UI isolate like
  /// [_getEventIsolate], through static helpers only.
  static Future<int> _reportContentIsolate(
          int address, String roomId, String eventId, String reason) =>
      Isolate.run(() => _reportContentInIsolate(address, roomId, eventId, reason));

  static int _reportContentInIsolate(
      int handleAddress, String roomId, String eventId, String reason) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final call = lib.lookupFunction<_ReportContentC, _ReportContentDart>(
        'barechat_report_content');
    final r = roomId.toNativeUtf8(allocator: malloc);
    final e = eventId.toNativeUtf8(allocator: malloc);
    final rs = reason.toNativeUtf8(allocator: malloc);
    try {
      return call(Pointer<Void>.fromAddress(handleAddress), r, e, rs);
    } finally {
      malloc.free(r);
      malloc.free(e);
      malloc.free(rs);
    }
  }
  @override Future<String?> getEvent(String roomId, String eventId) async {
    _check();
    if (_handle == nullptr) return null;
    final address = _handle.address;
    return _guardedOffIsolate(() => _getEventIsolate(address, roomId, eventId));
  }

  /// A cache miss makes the core fetch the event from the server inside
  /// `block_on`; called directly that parked the UI isolate for as long as the
  /// network took, once per pinned message. Static, so the isolate message
  /// carries no `this` and no DynamicLibrary.
  static Future<String?> _getEventIsolate(
          int address, String roomId, String eventId) =>
      Isolate.run(() => _getEventInIsolate(address, roomId, eventId));

  static String? _getEventInIsolate(
      int handleAddress, String roomId, String eventId) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final call = lib.lookupFunction<_GetEventC, _GetEventDart>('barechat_get_event');
    final freeString =
        lib.lookupFunction<_FreeStringC, _FreeStringDart>('barechat_free_string');
    final r = roomId.toNativeUtf8(allocator: malloc);
    final e = eventId.toNativeUtf8(allocator: malloc);
    try {
      final ptr = call(Pointer<Void>.fromAddress(handleAddress), r, e);
      if (ptr == nullptr) return null;
      final s = ptr.toDartString();
      freeString(ptr);
      return s;
    } finally {
      malloc.free(r);
      malloc.free(e);
    }
  }
  /// purpose: Room state of one event type as the merged JSON content, read as a
  ///   job so the UI isolate never parks on it (an empty `m.room.encryption`
  ///   answer asks the server, up to 8 s). Null when the room is unknown.
  @override
  Future<String?> getStateEvent(String roomId, String eventType) async {
    _check();
    final r = _toUtf8(roomId);
    final t = _toUtf8(eventType);
    final op = 'get_state_event:${_readSeq++}';
    final o = _toUtf8(op);
    try {
      if (_getStateEventStart(_handle, r, t, o) != 0) return null;
    } finally { malloc.free(r); malloc.free(t); malloc.free(o); }
    final data = jsonDecode(await _pollJobText(op, 'GetStateEvent'));
    return data is Map ? data['content'] as String? : null;
  }
  // REQ-EMOJI-006/REQ-EMOJI-019: raw-JSON passthrough, same shape as
  // getStateEvent above — not auto-generated (see ffi_spec.yaml's comment)
  // since the generic string wrapper would decode-then-`.toString()` this
  // instead of returning the real JSON.
  @override Future<String?> getRoomImagePack(String roomId) async {
    _check();
    if (_handle == nullptr) return null;
    final address = _handle.address;
    return _guardedOffIsolate(() => _getRoomImagePackIsolate(address, roomId));
  }

  static Future<String?> _getRoomImagePackIsolate(int address, String roomId) =>
      Isolate.run(() =>
          _stringCallArgsInIsolate(address, 'barechat_get_room_image_pack', [roomId]));

  // REQ-EMOJI-006: account-wide image pack — same raw-JSON-passthrough
  // override reason as getRoomImagePack above, just no room_id param/no
  // string to malloc/free here.
  @override Future<String?> getUserImagePack() async {
    _check();
    if (_handle == nullptr) return null;
    final address = _handle.address;
    return _guardedOffIsolate(() => _getUserImagePackIsolate(address));
  }

  static Future<String?> _getUserImagePackIsolate(int address) => Isolate.run(
      () => _stringCallArgsInIsolate(address, 'barechat_get_user_image_pack', []));

  // REQ-CHAT-052: send a well-formed custom state event (developer/advanced
  // affordance). [contentJson] must be a JSON object string.
  @override
  Future<String?> sendStateEvent(String roomId, String eventType, String stateKey, String contentJson) async {
    _check();
    final r = _toUtf8(roomId);
    final t = _toUtf8(eventType);
    final k = _toUtf8(stateKey);
    final c = _toUtf8(contentJson);
    final op = 'send_state_event:${_sendSeq++}';
    final o = _toUtf8(op);
    try {
      final start = _sendStateEventStart(_handle, r, t, k, c, o);
      if (start != 0) throw Exception(_lastFfiError('SendStateEvent'));
    } finally { malloc.free(r); malloc.free(t); malloc.free(k); malloc.free(c); malloc.free(o); }
    final data = await _pollSendJob(op, 'SendStateEvent');
    return data['event_id']?.toString();
  }

  // REQ-CHAT-046/REQ-MISC-006 (MSC3489 live location beacon): see the Rust
  // doc comments on barechat_start_location_beacon/barechat_send_beacon_
  // update/barechat_stop_location_beacon for the on-wire event shapes.
  // REQ-CALL-001/002/003, REQ-E2EE-006: real Matrix VoIP call-signaling
  // event (m.call.invite/answer/candidates/hangup/...) — see
  // barechat_send_call_event's Rust doc comment for why this is separate
  // from sendMessage/sendStateEvent, and how it gets E2EE for free via
  // Room::send_raw when the room is encrypted.
  @override
  Future<String?> sendCallEvent(String roomId, String eventType, String contentJson) async {
    _check();
    final r = _toUtf8(roomId);
    final t = _toUtf8(eventType);
    final c = _toUtf8(contentJson);
    try {
      final ptr = _sendCallEvent(_handle, r, t, c);
      final json = _fromUtf8(ptr);
      final data = decodeCoreJson(json) as Map<String, dynamic>;
      return data['event_id']?.toString();
    } finally { malloc.free(r); malloc.free(t); malloc.free(c); }
  }

  // REQ-CHAT-013: per-recipient read receipts for a "Message Info" sheet.
  @override
  Future<List<Map<String, dynamic>>> getReceipts(String roomId, String eventId) async {
    _check();
    if (_handle == nullptr) return const [];
    final address = _handle.address;
    final json = await _guardedOffIsolate(
        () => _getReceiptsIsolate(address, roomId, eventId));
    if (json == null) return const [];
    final data = jsonDecode(json);
    if (data is List) return data.cast<Map<String, dynamic>>();
    return const [];
  }

  /// Read on room open, once per message-info sheet; called directly it parked
  /// the UI isolate inside the core. Static, so the isolate message carries
  /// no `this` and no DynamicLibrary.
  static Future<String?> _getReceiptsIsolate(
          int address, String roomId, String eventId) =>
      Isolate.run(() => _stringCallArgsInIsolate(
          address, 'barechat_get_receipts', [roomId, eventId]));

  /// One `String f(handle, args...)` core call on the isolate it runs on:
  /// strings in and out, freed here. Null when the core returns null.
  static String? _stringCallArgsInIsolate(
      int handleAddress, String symbol, List<String> args) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final freeString =
        lib.lookupFunction<_FreeStringC, _FreeStringDart>('barechat_free_string');
    final handle = Pointer<Void>.fromAddress(handleAddress);
    final ptrs = [for (final a in args) a.toNativeUtf8(allocator: malloc)];
    try {
      final Pointer<Utf8> out;
      switch (args.length) {
        case 0:
          out = lib
              .lookupFunction<_GetUserImagePackC, _GetUserImagePackDart>(symbol)(
                  handle);
        case 1:
          out = lib
              .lookupFunction<_GetRoomImagePackC, _GetRoomImagePackDart>(symbol)(
                  handle, ptrs[0]);
        case 2:
          out = lib.lookupFunction<_GetReceiptsC, _GetReceiptsDart>(symbol)(
              handle, ptrs[0], ptrs[1]);
        default:
          throw ArgumentError('unsupported arity ${args.length}');
      }
      if (out == nullptr) return null;
      final s = out.toDartString();
      freeString(out);
      return s;
    } finally {
      for (final p in ptrs) {
        malloc.free(p);
      }
    }
  }

  // REQ-CHAT-060: a user's last-known presence (local store, no network
  // round trip). Returns null when nothing has ever been observed.
  @override
  Future<Map<String, dynamic>?> getPresence(String userId) async {
    _check();
    final u = _toUtf8(userId);
    try {
      final ptr = _getPresence(_handle, u);
      final json = _fromUtf8(ptr);
      final data = jsonDecode(json) as Map<String, dynamic>;
      if (data.isEmpty || (data['presence']?.toString() ?? '').isEmpty) return null;
      return data;
    } finally { malloc.free(u); }
  }
  // REQ-E2EE-009: the homeserver may require User-Interactive Auth (a
  // password) to delete a device — barechat_delete_device (lib.rs) sets the
  // same UIA_REQUIRED sentinel bootstrapCrossSigning does when that happens,
  // instead of the generic "Delete device failed" this used to throw
  // unconditionally (which made the call simply fail outright on any
  // homeserver enforcing UIA here, with no way to retry).
  @override Future<void> deleteDevice(String deviceId) async {
    _check();
    final d = _toUtf8(deviceId);
    try {
      final res = _deleteDevice(_handle, d);
      if (res != 0) {
        final err = _lastFfiError('Delete device');
        if (err.contains('UIA_REQUIRED')) throw const UiaRequiredException();
        throw Exception(err);
      }
    } finally { malloc.free(d); }
  }
  @override Future<void> deleteDeviceWithPassword(String deviceId, String password) async {
    _check();
    final d = _toUtf8(deviceId);
    final p = _toUtf8(password);
    try {
      final res = _deleteDeviceWithPassword(_handle, d, p);
      if (res != 0) throw Exception(_lastFfiError('Delete device'));
    } finally { malloc.free(d); malloc.free(p); }
  }
  @override Future<void> renameDevice(String deviceId, String displayName) async {
    _check();
    final d = _toUtf8(deviceId);
    final n = _toUtf8(displayName);
    try {
      final res = _renameDevice(_handle, d, n);
      if (res != 0) throw Exception(_lastFfiError('Rename device'));
    } finally { malloc.free(d); malloc.free(n); }
  }
  /// purpose: Startup progress from the core (stage, rooms probed so far);
  ///   the none value when the library predates it or the call fails.
  @override
  BCStartupProgress readStartupProgress() {
    if (!_available || _handle == nullptr) return BCStartupProgress.none;
    try {
      final ptr = _startupProgress(_handle);
      if (ptr == nullptr) return BCStartupProgress.none;
      return BCStartupProgress.fromJson(
          jsonDecode(_fromUtf8(ptr)) as Map<String, dynamic>);
    } catch (_) {
      return BCStartupProgress.none;
    }
  }
  /// #1846: creates secret storage plus the server-side key backup when the
  /// account has none. Returns the decoded core JSON: `state` is `created`
  /// (then `recovery_key` is present, once), `enabled`, `needs_recovery_key`
  /// (enter the key via [recoverBackup]) or `unknown`; a core failure throws.
  Future<Map<String, dynamic>> ensureHistoryBackup() async {
    _check();
    final ptr = _ensureHistoryBackup(_handle);
    if (ptr == nullptr) throw Exception('ensure history backup failed');
    final data = decodeCoreJson(_fromUtf8(ptr)) as Map<String, dynamic>;
    return data;
  }
  @override Future<String?> getRecoveryKey() async { _check(); final ptr = _getRecoveryKey(_handle); if (ptr == nullptr) return null; final json = _fromUtf8(ptr); final data = decodeCoreJson(json) as Map<String, dynamic>; return data['recovery_key']?.toString(); }
  @override Future<void> ignoreUser(String userId) { _check(); final u = _toUtf8(userId); try { final r = _ignoreUser(_handle, u); if (r != 0) throw Exception('Ignore failed'); } finally { malloc.free(u); } return Future.value(); }
  @override Future<void> unignoreUser(String userId) { _check(); final u = _toUtf8(userId); try { final r = _unignoreUser(_handle, u); if (r != 0) throw Exception('Unignore failed'); } finally { malloc.free(u); } return Future.value(); }

  /// purpose: The account's ignored user ids, a fresh server fetch run as a job
  ///   so the UI isolate never parks on it.
  @override
  Future<List<String>> getIgnoredUsers() async {
    if (!_available || _handle == nullptr) return const [];
    final op = 'get_ignored_users:${_readSeq++}';
    final o = _toUtf8(op);
    try {
      if (_getIgnoredUsersStart(_handle, o) != 0) return const [];
    } finally { malloc.free(o); }
    final data = jsonDecode(await _pollJobText(op, 'GetIgnoredUsers')) as List;
    return data.map((u) => u.toString()).toList();
  }
  @override Future<void> syncStart({String? since}) async { _check(); final s = since != null ? _toUtf8(since) : nullptr; try { final r = _syncStart(_handle, s); if (r != 0) throw Exception(_lastFfiError('Sync start')); } finally { if (s != nullptr) malloc.free(s); } }
  @override Future<BCSyncResult?> syncPoll() async { _check(); final ptr = _syncPoll(_handle); final json = _fromUtf8(ptr); final data = decodeCoreJson(json) as Map<String, dynamic>; if (data.isEmpty) return null; final rooms = (data['rooms'] as List?)?.map((r) => BCRoom.fromJson(r as Map<String, dynamic>)).toList() ?? []; return BCSyncResult(data['next_batch'] as String, rooms: rooms); }
  @override Future<String?> getAccessToken() async {
    _check();
    final ptr = _getAccessToken(_handle);
    return ptr != nullptr ? _fromUtf8(ptr) : null;
  }
  // REQ-MEDIA-039/041: synchronous variant — see matrix_backend.dart's doc
  // comment on getAccessTokenSync for why. Reuses the exact same
  // synchronous FFI call as getAccessToken() above (never a network round
  // trip), just not wrapped in an async/Future signature.
  @override String? getAccessTokenSync() {
    _check();
    final ptr = _getAccessToken(_handle);
    return ptr != nullptr ? _fromUtf8(ptr) : null;
  }
  /// REQ-ROOM-025: see MatrixBackend.exportSession's doc comment. Uses
  /// `_handle` (an existing, already-authenticated Client) — see
  /// barechat_export_session's Rust doc comment for why this reads the
  /// LIVE client's session rather than whatever happens to be on disk.
  /// Returns the export file's JSON text verbatim (not re-encoded) so
  /// what's written to disk is exactly what Rust produced.
  @override
  Future<String> exportSession(String passphrase) async {
    _check();
    final p = _toUtf8(passphrase);
    try {
      final ptr = _exportSession(_handle, p);
      final json = _fromUtf8(ptr);
      decodeCoreJson(json);
      return json;
    } finally { malloc.free(p); }
  }
  /// REQ-ROOM-025: see MatrixBackend.importSession's doc comment.
  /// Deliberately does NOT pass `_handle` — barechat_import_session takes a
  /// bare db_path instead, because it has to run BEFORE any Client/store
  /// exists at that path (see its Rust doc comment).
  @override
  Future<String> importSession(String dbPath, String exportJson, String passphrase,
      {String? storeKey}) async {
    _check();
    final d = _toUtf8(dbPath);
    final e = _toUtf8(exportJson);
    final p = _toUtf8(passphrase);
    // At-rest key of the store being imported INTO — distinct from
    // [passphrase], which unwraps the export file itself. Without it the
    // imported access token lands on disk in plaintext.
    final k = _toUtf8(storeKey ?? '');
    try {
      final ptr = _importSession(d, e, p, k);
      final json = _fromUtf8(ptr);
      final data = decodeCoreJson(json) as Map<String, dynamic>;
      return data['homeserver']?.toString() ?? '';
    } finally { malloc.free(d); malloc.free(e); malloc.free(p); malloc.free(k); }
  }
  // REQ-MISC-016 (MSC4133): custom profile fields.
  @override Future<void> setProfileField(String key, String value) async {
    _check(); final k = _toUtf8(key); final v = _toUtf8(value);
    try {
      final result = _setProfileField(_handle, k, v);
      if (result != 0) throw Exception(_lastFfiError('Set profile field'));
    } finally { malloc.free(k); malloc.free(v); }
  }
  @override Future<String?> getProfileField(String key) async {
    _check(); final k = _toUtf8(key);
    try {
      final ptr = _getProfileField(_handle, k);
      final value = _fromUtf8(ptr);
      if (value.isNotEmpty) return value;
      final err = _lastFfiError('getProfileField');
      // Empty result only means "field not set" — throw only if Rust
      // recorded a real error (same convention as getOwnDisplayName).
      if (err != 'getProfileField failed') throw Exception(err);
      return null;
    } finally { malloc.free(k); }
  }
  @override Future<void> deleteProfileField(String key) async {
    _check(); final k = _toUtf8(key);
    try {
      final result = _deleteProfileField(_handle, k);
      if (result != 0) throw Exception(_lastFfiError('Delete profile field'));
    } finally { malloc.free(k); }
  }
  @override Future<List<Map<String, String>>> listCustomProfileFields() async {
    _check();
    // Logged out: nothing to ask the server, so no isolate and no network.
    if (!isLoggedIn) return [];
    // Off the UI isolate: the call blocks on the network.
    final addr = _handle.address;
    final json = await _guardedOffIsolate(() => Isolate.run(() {
      final lib = _tryLoadLibrary();
      if (lib == null) return '[]';
      final free = lib.lookupFunction<_FreeStringC, _FreeStringDart>('barechat_free_string');
      final call = lib.lookupFunction<_ListCustomProfileFieldsC, _ListCustomProfileFieldsDart>('barechat_list_custom_profile_fields');
      final ptr = call(Pointer<Void>.fromAddress(addr));
      if (ptr == nullptr) return '[]';
      final r = ptr.toDartString();
      free(ptr);
      return r;
    }));
    final data = jsonDecode(json);
    if (data is! List) return [];
    return data.map((e) {
      final m = e as Map;
      return {'key': m['key']?.toString() ?? '', 'value': m['value']?.toString() ?? ''};
    }).toList();
  }
  @override Future<void> sendPollResponse(String roomId, String pollEventId, List<String> answerIds) async {
    _check(); final r = _toUtf8(roomId); final p = _toUtf8(pollEventId); final a = _toUtf8(jsonEncode(answerIds));
    try { final result = _sendPollResponse(_handle, r, p, a); if (result != 0) throw Exception('Send poll response failed'); }
    finally { malloc.free(r); malloc.free(p); malloc.free(a); }
  }
  @override Future<void> setPowerLevel(String roomId, String userId, int level) async {
    _check(); final r = _toUtf8(roomId); final u = _toUtf8(userId);
    try { final result = _setUserPowerLevel(_handle, r, u, level); if (result != 0) throw Exception('Set power level failed'); }
    finally { malloc.free(r); malloc.free(u); }
  }
  @override Future<void> bootstrapCrossSigning() async {
    _check();
    final result = _bootstrapCrossSigning(_handle);
    if (result != 0) {
      final err = _lastFfiError('Bootstrap cross-signing');
      // Sentinel set by Rust (native/barechat_core/src/lib.rs, UIA_REQUIRED)
      // when the homeserver requires a password for this call — REQ-AUTH-026.
      if (err.contains('UIA_REQUIRED')) throw const UiaRequiredException();
      throw Exception(err);
    }
  }
  @override Future<void> bootstrapCrossSigningWithPassword(String password) async {
    _check(); final p = _toUtf8(password);
    try {
      final result = _bootstrapCrossSigningWithPassword(_handle, p);
      if (result != 0) throw Exception(_lastFfiError('Bootstrap cross-signing'));
    } finally { malloc.free(p); }
  }
  @override Future<void> recoverBackup(String recoveryKey) async {
    _check(); final k = _toUtf8(recoveryKey);
    try {
      final start = _recoverBackup(_handle, k);
      if (start != 0) throw Exception(_lastFfiError('RecoverBackup'));
    } finally { malloc.free(k); }
    await _awaitJob('recover_backup', action: 'RecoverBackup');
  }
  @override Future<List<Map<String, dynamic>>> verificationIncoming() async {
    _check();
    final ptr = _verificationIncoming(_handle);
    final data = jsonDecode(_fromUtf8(ptr));
    if (data is List) return data.cast<Map<String, dynamic>>();
    return [];
  }
  @override Future<void> verificationStart(String userId, String deviceId) async {
    _check(); final u = _toUtf8(userId); final d = _toUtf8(deviceId);
    try {
      final result = _verificationStart(_handle, u, d);
      if (result != 0) throw Exception(_lastFfiError('Start verification'));
    } finally { malloc.free(u); malloc.free(d); }
  }
  @override Future<void> verificationAccept(String userId, String flowId) async {
    _check(); final u = _toUtf8(userId); final f = _toUtf8(flowId);
    try {
      final result = _verificationAccept(_handle, u, f);
      if (result != 0) throw Exception(_lastFfiError('Accept verification'));
    } finally { malloc.free(u); malloc.free(f); }
  }
  @override Future<Map<String, dynamic>> verificationStatus() async {
    _check();
    final ptr = _verificationStatus(_handle);
    return decodeCoreJson(_fromUtf8(ptr)) as Map<String, dynamic>;
  }
  @override Future<void> verificationConfirm() async {
    _check();
    final result = _verificationConfirm(_handle);
    if (result != 0) throw Exception(_lastFfiError('Confirm verification'));
  }
  @override Future<void> verificationMismatch() async {
    _check();
    final result = _verificationMismatch(_handle);
    if (result != 0) throw Exception(_lastFfiError('Verification'));
  }
  @override Future<void> verificationCancel() async {
    _check();
    final result = _verificationCancel(_handle);
    if (result != 0) throw Exception(_lastFfiError('Cancel verification'));
  }
  @override Future<void> pinEvent(String roomId, String eventId) async {
    _check(); final r = _toUtf8(roomId); final e = _toUtf8(eventId);
    try { final result = _pinEvent(_handle, r, e); if (result != 0) throw Exception(_lastFfiError('PinEvent')); }
    finally { malloc.free(r); malloc.free(e); }
  }
  @override Future<void> unpinEvent(String roomId, String eventId) async {
    _check(); final r = _toUtf8(roomId); final e = _toUtf8(eventId);
    try { final result = _unpinEvent(_handle, r, e); if (result != 0) throw Exception(_lastFfiError('UnpinEvent')); }
    finally { malloc.free(r); malloc.free(e); }
  }
  @override Future<void> enableEncryption(String roomId) async {
    _check(); final r = _toUtf8(roomId);
    try { final result = _enableEncryption(_handle, r); if (result != 0) throw Exception(_lastFfiError('EnableEncryption')); }
    finally { malloc.free(r); }
  }
  @override Future<void> setUnreadFlag(String roomId, int unread) async {
    _check(); final r = _toUtf8(roomId);
    try { final result = _setUnreadFlag(_handle, r, unread); if (result != 0) throw Exception(_lastFfiError('SetUnreadFlag')); }
    finally { malloc.free(r); }
  }
  @override Future<void> setIsDirect(String roomId, int isDirect) async {
    _check(); final r = _toUtf8(roomId);
    try { final result = _setIsDirect(_handle, r, isDirect); if (result != 0) throw Exception(_lastFfiError('SetIsDirect')); }
    finally { malloc.free(r); }
  }
  @override Future<void> discardRoomKey(String roomId) async {
    _check(); final r = _toUtf8(roomId);
    try { final result = _discardRoomKey(_handle, r); if (result != 0) throw Exception(_lastFfiError('DiscardRoomKey')); }
    finally { malloc.free(r); }
  }
  @override Future<void> clearMessageCache(String roomId) async {
    _check(); final r = _toUtf8(roomId);
    try { final result = _clearMessageCache(_handle, r); if (result != 0) throw Exception(_lastFfiError('ClearMessageCache')); }
    finally { malloc.free(r); }
  }
  @override Future<String?> getRoomNotificationMode(String roomId) async {
    _check(); final r = _toUtf8(roomId);
    try { final ptr = _getRoomNotificationMode(_handle, r); if (ptr == nullptr) return null; final s = _fromUtf8(ptr); final data = jsonDecode(s) as Map<String, dynamic>; return data['mode'] as String?; }
    finally { malloc.free(r); }
  }
  @override Future<void> setRoomNotificationMode(String roomId, String mode) async {
    _check(); final r = _toUtf8(roomId); final m = mode == 'mute' ? 2 : (mode == 'mentions' ? 1 : 0);
    try { final result = _setRoomNotificationMode(_handle, r, m); if (result != 0) throw Exception(_lastFfiError('SetRoomNotificationMode')); }
    finally { malloc.free(r); }
  }
  @override Future<void> unmuteRoom(String roomId, bool isEncrypted, bool isOneToOne) async {
    _check(); final r = _toUtf8(roomId);
    try { final result = _unmuteRoom(_handle, r, isEncrypted ? 1 : 0, isOneToOne ? 1 : 0); if (result != 0) throw Exception(_lastFfiError('UnmuteRoom')); }
    finally { malloc.free(r); }
  }
  @override Future<void> setRoomFavourite(String roomId, bool isFavourite) async {
    _check(); final r = _toUtf8(roomId);
    try { final result = _setRoomFavourite(_handle, r, isFavourite ? 1 : 0); if (result != 0) throw Exception(_lastFfiError('SetRoomFavourite')); }
    finally { malloc.free(r); }
  }
  @override Future<void> setRoomLowPriority(String roomId, bool isLowPriority) async {
    _check(); final r = _toUtf8(roomId);
    try { final result = _setRoomLowPriority(_handle, r, isLowPriority ? 1 : 0); if (result != 0) throw Exception(_lastFfiError('SetRoomLowPriority')); }
    finally { malloc.free(r); }
  }
  @override Future<void> setRoomArchived(String roomId, bool isArchived) async {
    _check(); final r = _toUtf8(roomId);
    try { final result = _setRoomArchived(_handle, r, isArchived ? 1 : 0); if (result != 0) throw Exception(_lastFfiError('SetRoomArchived')); }
    finally { malloc.free(r); }
  }
  @override Future<List<BCSearchResult>> searchMessages(String query) async {
    _check(); final q = _toUtf8(query);
    try { final ptr = _searchMessages(_handle, q, 20); if (ptr == nullptr) return []; final s = _fromUtf8(ptr); final data = jsonDecode(s); if (data is Map && data['error'] != null) throw Exception(data['error']); final list = (data as List?) ?? []; return list.map((e) => BCSearchResult.fromJson(e as Map<String, dynamic>)).toList(); }
    finally { malloc.free(q); }
  }

  // ── Stories (REQ-CHAT-016 / REQ-MISC-018) — see matrix_backend.dart's doc
  // comments on each method for the contract; native/barechat_core/src/
  // lib.rs's "stories" section for the Rust side.
  @override Future<String?> ensureStoryRoom() async {
    _check();
    final start = _ensureStoryRoom(_handle);
    if (start != 0) throw Exception(_lastFfiError('EnsureStoryRoom'));
    final data = await _awaitJob('ensure_story_room', action: 'EnsureStoryRoom');
    return data['room_id']?.toString();
  }

  @override Future<String?> postStory(
    String roomId,
    List<int> data,
    String mimeType,
    String storyMediaMsgtype, {
    String? filename,
    String overlayText = '',
    double overlayDx = -1.0,
    double overlayDy = -1.0,
  }) async {
    _check();
    final r = _toUtf8(roomId);
    final mime = _toUtf8(mimeType);
    final fname = filename != null ? _toUtf8(filename) : nullptr;
    final smt = _toUtf8(storyMediaMsgtype);
    final ov = _toUtf8(overlayText);
    final ptr = _mallocBytes(data);
    try {
      final start = _postStory(_handle, r, ptr, data.length, mime, fname, smt, ov, overlayDx, overlayDy);
      if (start != 0) throw Exception(_lastFfiError('PostStory'));
    } finally {
      malloc.free(r); malloc.free(ptr); malloc.free(mime);
      if (fname != nullptr) malloc.free(fname);
      malloc.free(smt); malloc.free(ov);
    }
    final result = await _awaitJob('post_story', action: 'PostStory');
    return result['event_id']?.toString();
  }

  @override Future<void> inviteStoryViewer(String userId) async {
    _check();
    final u = _toUtf8(userId);
    try {
      final start = _inviteStoryViewer(_handle, u);
      if (start != 0) throw Exception(_lastFfiError('InviteStoryViewer'));
    } finally { malloc.free(u); }
    await _awaitJob('invite_story_viewer', action: 'InviteStoryViewer');
  }

  @override Future<void> removeStoryViewer(String userId) async {
    _check();
    final u = _toUtf8(userId);
    try {
      final start = _removeStoryViewer(_handle, u);
      if (start != 0) throw Exception(_lastFfiError('RemoveStoryViewer'));
    } finally { malloc.free(u); }
    await _awaitJob('remove_story_viewer', action: 'RemoveStoryViewer');
  }

  @override Future<List<Map<String, dynamic>>> listStoryViewers() async {
    _check();
    final start = _listStoryViewers(_handle);
    if (start != 0) throw Exception(_lastFfiError('ListStoryViewers'));
    final data = await _awaitJob('list_story_viewers', action: 'ListStoryViewers');
    final list = (data['viewers'] as List?) ?? const [];
    return list.cast<Map<String, dynamic>>();
  }

  @override Future<List<Map<String, dynamic>>> storyFeed() async {
    _check();
    final start = _storyFeed(_handle);
    if (start != 0) throw Exception(_lastFfiError('StoryFeed'));
    final data = await _awaitJob('story_feed', action: 'StoryFeed');
    final list = (data['authors'] as List?) ?? const [];
    return list.cast<Map<String, dynamic>>();
  }

  @override Future<List<Map<String, dynamic>>> getStoryItems(String roomId) async {
    _check();
    final r = _toUtf8(roomId);
    try {
      final start = _getStoryItems(_handle, r);
      if (start != 0) throw Exception(_lastFfiError('GetStoryItems'));
    } finally { malloc.free(r); }
    final data = await _awaitJob('get_story_items', action: 'GetStoryItems');
    final list = (data['items'] as List?) ?? const [];
    return list.cast<Map<String, dynamic>>();
  }

  @override Future<void> markStorySeen(String roomId, String eventId) async {
    _check();
    final r = _toUtf8(roomId); final e = _toUtf8(eventId);
    try {
      final result = _markStorySeen(_handle, r, e);
      if (result != 0) throw Exception(_lastFfiError('MarkStorySeen'));
    } finally { malloc.free(r); malloc.free(e); }
  }

  @override Future<void> deleteStory(String roomId, String eventId) async {
    _check();
    final r = _toUtf8(roomId); final e = _toUtf8(eventId);
    try {
      final result = _deleteStory(_handle, r, e);
      if (result != 0) throw Exception(_lastFfiError('DeleteStory'));
    } finally { malloc.free(r); malloc.free(e); }
  }

  // __AUTO_METHODS__

  @override
  Future<String?> sendMessage(String roomId, String jsonContent) async {
    _check();
    final r = _toUtf8(roomId);
    final j = _toUtf8(jsonContent);
    // Off the UI isolate: barechat_send_message waits up to 20 s for the
    // server's confirmation and parks the calling thread meanwhile, which on
    // this isolate froze every frame (Choreographer "Skipped 1199 frames" on a
    // slow homeserver). barechat_send_message_start returns at once and runs the
    // same wait as a Rust job, polled here with the isolate free in between —
    // the same start+poll pattern as createRoom/uploadMedia. The op name is
    // unique per call because a job slot with the same name is replaced.
    final op = 'send_message:${_sendSeq++}';
    final o = _toUtf8(op);
    try {
      final start = _sendMessageStart(_handle, r, j, o);
      if (start != 0) throw Exception(_lastFfiError('SendMessage'));
    } finally { malloc.free(r); malloc.free(j); malloc.free(o); }
    // Same cap as _awaitJob (5 minutes); the Rust wait itself ends at 20 s.
    final po = _toUtf8(op);
    try {
      for (var i = 0; i < 15000; i++) {
        final ptr = _jobPoll(_handle, po);
        // Plain error text, as the blocking call gave: chat_controller matches on it.
        final data = decodeCoreJson(_fromUtf8(ptr)) as Map<String, dynamic>;
        if (data.isNotEmpty) {
          // REQ-CHAT-064/065: barechat_send_message routes through
          // matrix-sdk's own persisted send queue (see its own doc comment in
          // native/barechat_core/src/lib.rs). A message that's durably queued
          // but not yet confirmed sent (still trying, or waiting to retry after
          // a recoverable/offline error) comes back as `{"queued": true,
          // "local_id": ...}` rather than a plain event id — distinct from a
          // real failure so callers (chat_controller.dart's sendText) can tell
          // "not confirmed yet, will keep trying" apart from "given up".
          if (data['queued'] == true) {
            throw MessageQueuedException(data['local_id']?.toString() ?? '');
          }
          return data['event_id']?.toString();
        }
        await Future.delayed(const Duration(milliseconds: 20));
      }
    } finally { malloc.free(po); }
    throw Exception('SendMessage timed out');
  }

  int _sendSeq = 0;

  /// REQ-CHAT-064/065: see [MatrixBackend.getPendingSends].
  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async {
    _check();
    final r = _toUtf8(roomId);
    try {
      final ptr = _getPendingSends(_handle, r);
      final json = _fromUtf8(ptr);
      final data = jsonDecode(json);
      if (data is Map && data.containsKey('error')) return const [];
      return (data as List).cast<Map<String, dynamic>>();
    } finally { malloc.free(r); }
  }

  @override
  Future<void> sendReaction(String roomId, String eventId, String reaction) async {
    _check();
    final r = _toUtf8(roomId);
    final e = _toUtf8(eventId);
    final re = _toUtf8(reaction);
    final op = 'send_reaction:${_sendSeq++}';
    final o = _toUtf8(op);
    try {
      final start = _sendReactionStart(_handle, r, e, re, o);
      if (start != 0) throw Exception('Reaction failed');
    } finally { malloc.free(r); malloc.free(e); malloc.free(re); malloc.free(o); }
    await _pollSendJob(op, 'Reaction');
  }

  /// Polls the job started by one of the `barechat_send_*_start` calls until
  /// it has a result, with the isolate free in between, and returns the
  /// decoded result. A job error is thrown as plain `Exception(text)`, the
  /// text the blocking call's `{"error": ...}` carried. Same 5-minute cap as
  /// _awaitJob.
  Future<Map<String, dynamic>> _pollSendJob(String op, String what) async {
    final po = _toUtf8(op);
    try {
      for (var i = 0; i < 15000; i++) {
        final ptr = _jobPoll(_handle, po);
        final data = decodeCoreJson(_fromUtf8(ptr)) as Map<String, dynamic>;
        if (data.isNotEmpty) return data;
        await Future.delayed(const Duration(milliseconds: 20));
      }
    } finally { malloc.free(po); }
    throw Exception('$what timed out');
  }

  /// purpose: Tells the room whether the user is typing. The core sends the
  /// notice to the server inside the call and waits for the answer, so on the
  /// UI isolate a slow or unreachable server would hold the app for the 30 s
  /// network timeout while the user types (the same class as [markRead]). It
  /// runs on a short-lived isolate, one call per room at a time with only the
  /// newest state kept behind it: a notice that is overtaken by a newer one is
  /// worth nothing. A notice that fails is logged and dropped, as before (the
  /// core's return code was never looked at).
  @override
  Future<void> setTyping(String roomId, bool typing) async {
    _check();
    if (_handle == nullptr) return;
    try {
      await _setTypingSender.send(
        roomId,
        typing ? '1' : '0',
        (state) => _handle == nullptr
            ? Future<void>.value()
            : _roomStrCallOffUi('barechat_set_typing', roomId, state),
      );
    } catch (e) {
      PerfTrace.event('set_typing_failed', error: e);
    }
  }

  final LatestWinsSender<String> _setTypingSender = LatestWinsSender<String>();

  /// purpose: Marks a room read up to [eventId]. The core sends the receipt to
  /// the server inside the call and waits for the answer; run on the UI isolate
  /// that wait held the whole app, measured at 30 003 ms (the network timeout)
  /// the first time a room was opened while the server was unreachable, with
  /// the watchdog naming `mark_read` the whole time. So it runs on a short-lived
  /// isolate, one call per room at a time with only the newest event kept
  /// behind it. A receipt that fails is not an error the caller can act on (it
  /// never was: the core's return code was ignored), so it is logged and
  /// dropped.
  @override
  Future<void> markRead(String roomId, String eventId) async {
    _check();
    if (_handle == nullptr) return;
    try {
      await _markReadSender.send(
        roomId,
        eventId,
        (event) => _handle == nullptr
            ? Future<void>.value()
            : _roomStrCallOffUi('barechat_mark_read', roomId, event),
      );
    } catch (e) {
      PerfTrace.event('mark_read_failed', error: e);
    }
  }

  final LatestWinsSender<String> _markReadSender = LatestWinsSender<String>();

  /// A core call of the shape `int f(handle, str, str)` on a short-lived
  /// isolate, under the dispose guard, timed as `bg:<name>`. Like
  /// [_stringCallOffUi], the isolate is spawned by a static helper.
  Future<void> _roomStrCallOffUi(String symbol, String first, String second) {
    final address = _handle.address;
    return PerfTrace.background(
      symbol.replaceFirst('barechat_', ''),
      () => _guardedOffIsolate(
        () => _roomStrCallIsolate(symbol, address, first, second),
      ),
    );
  }

  static Future<void> _roomStrCallIsolate(
          String symbol, int address, String first, String second) =>
      Isolate.run(() => _roomStrCallInIsolate(symbol, address, first, second));

  static void _roomStrCallInIsolate(
      String symbol, int handleAddress, String first, String second) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final call = lib.lookupFunction<_MarkReadC, _MarkReadDart>(symbol);
    final a = first.toNativeUtf8(allocator: malloc);
    final b = second.toNativeUtf8(allocator: malloc);
    try {
      call(Pointer<Void>.fromAddress(handleAddress), a, b);
    } finally {
      malloc.free(a);
      malloc.free(b);
    }
  }

  /// The room list runs in the core through `block_on` over the client's state
  /// store (sqlite) and, before the core cached its space-marker probes, the
  /// network. Measured on a real account of 209 rooms: `getRooms` held the UI
  /// isolate 71 s and 74 s at CPU 0.5% — waiting, not computing — and one frame
  /// took 145 s: no input, no scroll, no inspect port. So it runs on another
  /// isolate, where a slow read costs only the time until its answer.
  @override
  Future<List<BCRoom>> getRooms() async {
    _check();
    if (_handle == nullptr) return const [];
    return _parseRooms(await _stringCallOffUi('barechat_get_rooms'));
  }

  /// purpose: One room's metadata, read as a job so the UI isolate never parks
  ///   on it (the lookup asks the server for the space marker). Null for an
  ///   unknown room.
  @override
  Future<BCRoom?> getRoom(String roomId) async {
    _check();
    final r = _toUtf8(roomId);
    final op = 'get_room:${_readSeq++}';
    final o = _toUtf8(op);
    try {
      if (_getRoomStart(_handle, r, o) != 0) return null;
    } finally { malloc.free(r); malloc.free(o); }
    final json = await _pollJobText(op, 'GetRoom');
    if (json == 'null') return null;
    return BCRoom.fromJson(jsonDecode(json) as Map<String, dynamic>);
  }

  /// purpose: A room's full member list, read as a job so the UI isolate never
  ///   parks on it (the first read of a room can ask the server for the list).
  @override
  Future<List<BCUser>> getMembers(String roomId) => _members(roomId, false);

  /// purpose: A room's members from the local store only: no request, answers
  ///   in milliseconds, possibly incomplete until [getMembers] has run.
  @override
  Future<List<BCUser>> getMembersLocal(String roomId) => _members(roomId, true);

  Future<List<BCUser>> _members(String roomId, bool localOnly) async {
    _check();
    final r = _toUtf8(roomId);
    final op = 'get_members:${_readSeq++}';
    final o = _toUtf8(op);
    try {
      if (_getMembersStart(_handle, r, localOnly ? 1 : 0, o) != 0) return const [];
    } finally { malloc.free(r); malloc.free(o); }
    final data = jsonDecode(await _pollJobText(op, 'GetMembers')) as List;
    return data.map((m) => BCUser(
      (m as Map<String, dynamic>)['user_id'] as String,
      displayName: m['display_name']?.toString(),
      avatarUrl: m['avatar_url']?.toString(),
      membership: m['membership']?.toString(),
      powerLevel: (m['power_level'] as num?)?.toInt(),
    )).toList();
  }

  int _readSeq = 0;

  /// purpose: Poll a `*_start` job until it has a result, with the isolate free
  ///   in between, and return the raw result text. A job error is thrown as an
  ///   Exception carrying the core's text. Capped at 5 minutes; the core bounds
  ///   its own request at 60 s.
  Future<String> _pollJobText(String op, String what) async {
    final po = _toUtf8(op);
    try {
      for (var i = 0; i < 15000; i++) {
        final text = _fromUtf8(_jobPoll(_handle, po));
        if (text != '{}') {
          if (text.startsWith('{"error"')) {
            decodeCoreJson(text, what: what);
          }
          return text;
        }
        await Future.delayed(const Duration(milliseconds: 20));
      }
    } finally { malloc.free(po); }
    throw Exception('$what timed out');
  }

  /// REQ-FIND-011 (#1574): a real homeserver user-directory search — job-
  /// polled like getMessages (a genuine network round-trip, not a local
  /// cache read like getMembers' `members_no_sync`), so the UI never blocks
  /// on it.
  @override
  Future<List<BCUser>> searchUserDirectory(String query, {int limit = 10}) async {
    _check();
    final q = _toUtf8(query);
    try {
      final start = _searchUserDirectory(_handle, q, limit);
      if (start != 0) throw Exception(_lastFfiError('SearchUserDirectory'));
    } finally { malloc.free(q); }
    final data = await _awaitJob('search_users', action: 'SearchUserDirectory');
    final results = (data['results'] as List?) ?? const [];
    return results.map((m) => BCUser(
      (m as Map<String, dynamic>)['user_id'] as String,
      displayName: m['display_name']?.toString(),
      avatarUrl: m['avatar_url']?.toString(),
    )).toList();
  }

  @override
  Future<BCMessagesResult> getMessages(String roomId, {String? from, int limit = 30}) async {
    _check();
    final r = _toUtf8(roomId);
    final f = from != null ? _toUtf8(from) : nullptr;
    try {
      final start = _getMessages(_handle, r, f ?? nullptr, limit);
      if (start != 0) throw Exception(_lastFfiError('GetMessages'));
    } finally { malloc.free(r); if (f != nullptr) malloc.free(f); }
    final data = await _awaitJob('messages', action: 'GetMessages');
    final events = (data['events'] as List?)?.map((e) => BCEvent.fromJson(e as Map<String, dynamic>)).toList() ?? [];
    return BCMessagesResult(
      events,
      end: data['end']?.toString() ?? '',
      start: data['start']?.toString() ?? '',
      fromCache: data['fromCache'] == true,
    );
  }

  /// purpose: The reason string handed to `barechat_redact`; the native side
  ///   rejects a NULL pointer, so "no reason" is the empty string, never nullptr.
  /// input: reason: String? — optional redaction reason.
  /// output: String — the reason, or '' when absent.
  static String redactReasonArg(String? reason) => reason ?? '';

  @override
  Future<void> redact(String roomId, String eventId, {String? reason}) async {
    _check();
    final r = _toUtf8(roomId);
    final e = _toUtf8(eventId);
    final reas = _toUtf8(redactReasonArg(reason));
    final op = 'redact:${_sendSeq++}';
    final o = _toUtf8(op);
    try {
      final result = _redactStart(_handle, r, e, reas, o);
      // REQ-MOD-003 (bulk room-wide redact): this used to throw a bare
      // 'Redact failed' with no detail, unlike every other FFI call in this
      // file — silently discarding the real matrix-sdk error text
      // (barechat_redact's Rust side already records it via record_error).
      // A single-message delete only ever showed a generic "Delete failed"
      // SnackBar either way, so the gap was invisible until the bulk-redact
      // loop needed to tell a rate limit (M_LIMIT_EXCEEDED, worth retrying)
      // apart from a permanent rejection (M_FORBIDDEN, insufficient power —
      // worth giving up on immediately) by inspecting the message text, the
      // same technique friendlyError() in ui/utils.dart already uses.
      if (result != 0) throw Exception(_lastFfiError('Redact'));
    } finally { malloc.free(r); malloc.free(e); malloc.free(reas); malloc.free(o); }
    // A job error carries the same text the blocking call recorded for
    // _lastFfiError (the matrix-sdk error, "invalid event id", ...).
    await _pollSendJob(op, 'Redact');
  }

  @override
  Future<String?> createRoom({String? name, String? topic, bool isDm = false, List<String>? inviteUserIds}) async {
    _check();
    final n = name != null ? _toUtf8(name) : nullptr;
    final t = topic != null ? _toUtf8(topic) : nullptr;
    final invites = inviteUserIds != null && inviteUserIds.isNotEmpty ? _toUtf8(jsonEncode(inviteUserIds)) : nullptr;
    // REQ-E2EE-005: "encrypt new DMs/rooms by default" setting — read
    // straight from SharedPreferences (see gen_ffi.py's import_paths for why
    // not AppState) using the exact same key/default settings.xml declares
    // for `encryptNewRoomsByDefault`, so a user's toggle takes effect on the
    // very next room they create without this file needing to know about
    // AppState's in-memory settings cache at all.
    final prefs = await SharedPreferences.getInstance();
    final encryptByDefault = prefs.getBool('encryptNewRoomsByDefault') ?? false;
    try {
      final start = _createRoom(_handle, n ?? nullptr, t ?? nullptr, isDm ? 1 : 0, invites ?? nullptr, encryptByDefault ? 1 : 0);
      if (start != 0) throw Exception(_lastFfiError('CreateRoom'));
    } finally { if (n != nullptr) malloc.free(n); if (t != nullptr) malloc.free(t); if (invites != nullptr) malloc.free(invites); }
    final data = await _awaitJob('create_room', action: 'CreateRoom');
    return data['room_id']?.toString();
  }

  @override
  Future<String?> createSpace({String? name, String? topic, List<String>? inviteUserIds}) async {
    _check();
    final n = name != null ? _toUtf8(name) : nullptr;
    final t = topic != null ? _toUtf8(topic) : nullptr;
    final invites = inviteUserIds != null && inviteUserIds.isNotEmpty ? _toUtf8(jsonEncode(inviteUserIds)) : nullptr;
    try {
      final start = _createSpace(_handle, n ?? nullptr, t ?? nullptr, invites ?? nullptr);
      if (start != 0) throw Exception(_lastFfiError('CreateSpace'));
    } finally { if (n != nullptr) malloc.free(n); if (t != nullptr) malloc.free(t); if (invites != nullptr) malloc.free(invites); }
    final data = await _awaitJob('create_space', action: 'CreateSpace');
    return data['room_id']?.toString();
  }

  @override
  Future<void> addSpaceChild(String spaceId, String childRoomId, {bool suggested = false, String? order}) async {
    _check();
    final s = _toUtf8(spaceId); final c = _toUtf8(childRoomId);
    final o = order != null && order.isNotEmpty ? _toUtf8(order) : nullptr;
    try {
      final result = _addSpaceChild(_handle, s, c, suggested ? 1 : 0, o ?? nullptr);
      if (result != 0) throw Exception(_lastFfiError('AddSpaceChild'));
    } finally { malloc.free(s); malloc.free(c); if (o != nullptr) malloc.free(o); }
  }

  @override
  Future<void> removeSpaceChild(String spaceId, String childRoomId) async {
    _check();
    final s = _toUtf8(spaceId); final c = _toUtf8(childRoomId);
    try {
      final result = _removeSpaceChild(_handle, s, c);
      if (result != 0) throw Exception(_lastFfiError('RemoveSpaceChild'));
    } finally { malloc.free(s); malloc.free(c); }
  }

  @override
  Future<List<BCSpaceChild>> getSpaceChildren(String spaceId) async {
    _check();
    final s = _toUtf8(spaceId);
    try {
      final ptr = _getSpaceChildren(_handle, s);
      final json = _fromUtf8(ptr);
      final data = jsonDecode(json);
      if (data is List) return data.map((c) => BCSpaceChild.fromJson(c as Map<String, dynamic>)).toList();
      return [];
    } finally { malloc.free(s); }
  }

  @override
  Future<String?> uploadMedia(List<int> data, String mimeType, {String? filename}) async {
    _check();
    final mime = _toUtf8(mimeType);
    final fname = filename != null ? _toUtf8(filename) : nullptr;
    final ptr = _mallocBytes(data);
    try {
      final start = _uploadMedia(_handle, ptr, data.length, mime, fname ?? nullptr);
      if (start != 0) throw Exception(_lastFfiError('UploadMedia'));
    } finally { malloc.free(ptr); malloc.free(mime); if (fname != nullptr) malloc.free(fname); }
    final result = await _awaitJob('upload', action: 'UploadMedia');
    return result['content_uri']?.toString();
  }

  // Encrypted-attachment fix (media bytes in E2EE rooms were previously
  // uploaded/downloaded in plaintext — see upload_bytes_for_room in lib.rs):
  // room-aware upload, sticker re-encryption, and decrypt-to-local-file.
  @override
  Future<Map<String, dynamic>?> uploadMediaForRoom(String roomId, List<int> data, String mimeType, {String? filename}) async {
    _check();
    final r = _toUtf8(roomId);
    final mime = _toUtf8(mimeType);
    final fname = filename != null ? _toUtf8(filename) : nullptr;
    final ptr = _mallocBytes(data);
    try {
      final start = _uploadMediaForRoom(_handle, r, ptr, data.length, mime, fname ?? nullptr);
      if (start != 0) throw Exception(_lastFfiError('UploadMediaForRoom'));
    } finally {
      malloc.free(r); malloc.free(ptr); malloc.free(mime);
      if (fname != nullptr) malloc.free(fname);
    }
    return await _awaitJob('upload', action: 'UploadMediaForRoom');
  }

  // REQ-CHAT-064/065's own recorded gap ("media/voice sends still go through
  // their own upload+send path, unchanged by this fix"): routes the
  // attachment through matrix-sdk's own persisted RoomSendQueue via
  // barechat_send_media (native/barechat_core/src/lib.rs — see its own doc
  // comment for the durable-before-network / encrypted-attachment reasoning)
  // instead of uploadMediaForRoom + sendMessage's old two-step. Same
  // `{"queued":true,...}` -> MessageQueuedException contract as sendMessage.
  @override
  Future<Map<String, dynamic>?> sendMedia(
    String roomId,
    List<int> data,
    String mimeType,
    String filename, {
    String? caption,
    String? replyEventId,
    int? width,
    int? height,
    int? durationMs,
    bool isVoice = false,
    List<int>? thumbnailBytes,
    String? thumbnailMimeType,
    int? thumbnailWidth,
    int? thumbnailHeight,
  }) async {
    _check();
    final r = _toUtf8(roomId);
    final mime = _toUtf8(mimeType);
    final fname = _toUtf8(filename);
    final cap = _toUtf8(caption ?? '');
    final reply = _toUtf8(replyEventId ?? '');
    final infoJson = _toUtf8(jsonEncode({
      'width': ?width,
      'height': ?height,
      'duration_ms': ?durationMs,
      'is_voice': isVoice,
      'thumb_width': ?thumbnailWidth,
      'thumb_height': ?thumbnailHeight,
    }));
    final ptr = _mallocBytes(data);
    final hasThumb = thumbnailBytes != null && thumbnailBytes.isNotEmpty;
    final thumbPtr = hasThumb ? _mallocBytes(thumbnailBytes) : nullptr;
    final thumbMime = _toUtf8(thumbnailMimeType ?? '');
    final op = 'send_media:${_sendSeq++}';
    final o = _toUtf8(op);
    try {
      // The core copies data/thumb_data before this returns, so the buffers
      // can be freed in the finally below while the job is still running.
      final start = _sendMediaStart(
        _handle, r, ptr, data.length, mime, fname, cap, reply, infoJson,
        thumbPtr, hasThumb ? thumbnailBytes.length : 0, thumbMime, o,
      );
      if (start != 0) throw Exception(_lastFfiError('SendMedia'));
    } finally {
      malloc.free(r); malloc.free(mime); malloc.free(fname); malloc.free(cap);
      malloc.free(reply); malloc.free(infoJson); malloc.free(ptr);
      malloc.free(thumbMime); malloc.free(o);
      if (hasThumb) malloc.free(thumbPtr);
    }
    final result = await _pollSendJob(op, 'SendMedia');
    if (result['queued'] == true) {
      throw MessageQueuedException(result['local_id']?.toString() ?? '');
    }
    if (result['event_id'] == null) return null;
    return {
      'event_id': result['event_id'],
      'content': result['content'] as Map<String, dynamic>?,
    };
  }

  @override
  Future<Map<String, dynamic>?> prepareStickerMedia(String roomId, String mxcUrl) async {
    _check();
    final r = _toUtf8(roomId);
    final u = _toUtf8(mxcUrl);
    try {
      final start = _prepareStickerMedia(_handle, r, u);
      if (start != 0) throw Exception(_lastFfiError('PrepareStickerMedia'));
    } finally { malloc.free(r); malloc.free(u); }
    return await _awaitJob('prepare_sticker', action: 'PrepareStickerMedia');
  }

  @override
  Future<String?> decryptMedia(String jobId, String fileJson) async {
    _check();
    final j = _toUtf8(jobId);
    final f = _toUtf8(fileJson);
    try {
      final start = _decryptMedia(_handle, j, f);
      if (start != 0) throw Exception(_lastFfiError('DecryptMedia'));
    } finally { malloc.free(j); malloc.free(f); }
    final result = await _awaitJob('decrypt_media:$jobId', action: 'DecryptMedia');
    return result['path']?.toString();
  }

  // REQ-PLAT-026: barechat_media_cache_size/barechat_clear_media_cache
  // return a real value (bytes), not a 0/non-zero status code, so these
  // can't use the generic i32 auto-gen (which throws on non-zero and
  // discards the return value) — hand-written like decryptMedia above.
  @override
  Future<int> mediaCacheSize() async {
    if (!_available) return 0;
    return _mediaCacheSize(_handle);
  }

  /// The homeserver's upload limit (`m.upload.size`) in bytes, clamped to
  /// int32; -1 when unknown (no limit, request failed or timed out). Returns
  /// a value, not a status code, so it is hand-written like mediaCacheSize.
  @override
  Future<int> mediaUploadLimit() async {
    if (!_available) return -1;
    // The core call blocks on a network fetch (up to 10 s), so it runs on a
    // background isolate, with the same dispose guard as the profile reads.
    _ownProfileReadsInFlight++;
    try {
      final address = _handle.address;
      return await Isolate.run(() {
        final lib = _tryLoadLibrary();
        if (lib == null) return -1;
        final call = lib.lookupFunction<_MediaUploadLimitC, _MediaUploadLimitDart>(
            'barechat_media_upload_limit');
        return call(Pointer<Void>.fromAddress(address));
      });
    } finally {
      if (--_ownProfileReadsInFlight == 0 && _disposeDeferred) {
        _disposeDeferred = false;
        if (!_destroyed) {
          _destroyed = true;
          _destroy(_handle);
          _handle = nullptr;
        }
      }
    }
  }

  /// Deletes the cached, archived and plaintext-working copies of the given
  /// mxc urls (a locally erased message). Returns how many had anything.
  Future<int> eraseMedia(List<String> mxcUrls) async {
    if (!_available || mxcUrls.isEmpty) return 0;
    final u = _toUtf8(jsonEncode(mxcUrls));
    try { return _eraseMedia(_handle, u); } finally { malloc.free(u); }
  }

  /// Deletes every cached/archived media of a forgotten room.
  Future<int> eraseRoomMedia(String roomId) async {
    if (!_available) return 0;
    final r = _toUtf8(roomId);
    try { return _eraseRoomMedia(_handle, r); } finally { malloc.free(r); }
  }

  @override
  Future<int> clearMediaCache() async {
    if (!_available) return 0;
    return _clearMediaCache(_handle);
  }

  // Permanent media archive (docs/adr-local-history.md D6). Sizes cross the
  // FFI in KiB and are returned here in bytes.
  @override
  Future<void> archiveSentMedia(List<int> bytes) async {
    if (!_available || _handle == nullptr) return;
    final ptr = _mallocBytes(bytes);
    try {
      _archiveSentMedia(_handle, ptr, bytes.length);
    } finally {
      malloc.free(ptr);
    }
  }

  @override
  Future<int> mediaArchiveSize() async {
    if (!_available || _handle == nullptr) return 0;
    return _mediaArchiveSize(_handle) * 1024;
  }

  @override
  Future<int> deleteMediaArchive() async {
    if (!_available || _handle == nullptr) return 0;
    return _deleteMediaArchive(_handle) * 1024;
  }

  @override
  Future<int> pruneMediaCache({int maxAgeSecs = 0, int maxTotalMb = 0}) async {
    if (!_available || _handle == nullptr) return 0;
    // Purely local file I/O on the Rust side (no network) — a direct call,
    // not the async-job/poll pattern DecryptMedia above uses.
    return _pruneMediaCache(_handle, maxAgeSecs, maxTotalMb);
  }

  @override
  Future<String?> sendEdit(String roomId, String editEventId, String newText, {String msgtype = 'm.text', String? mentionsJson, String? originalContentJson}) async {
    _check();
    final r = _toUtf8(roomId);
    final e = _toUtf8(editEventId);
    final t = _toUtf8(newText);
    final mt = _toUtf8(msgtype);
    // REQ-CHAT-045: empty string (not null) means "no mentions" to the
    // native side (mentions_from_json treats both as absent).
    final mj = _toUtf8(mentionsJson ?? '');
    // REQ-MEDIA-044: empty string (not null) means "no original content to
    // preserve" — only meaningful (and required) when msgtype is a media
    // type; see barechat_send_edit's own doc comment in lib.rs.
    final ocj = _toUtf8(originalContentJson ?? '');
    final op = 'send_edit:${_sendSeq++}';
    final o = _toUtf8(op);
    try {
      final start = _sendEditStart(_handle, r, e, t, mt, mj, ocj, o);
      if (start != 0) throw Exception(_lastFfiError('SendEdit'));
    } finally { malloc.free(r); malloc.free(e); malloc.free(t); malloc.free(mt); malloc.free(mj); malloc.free(ocj); malloc.free(o); }
    final data = await _pollSendJob(op, 'SendEdit');
    return data['event_id']?.toString();
  }

  @override
  Future<String?> sendReply(String roomId, String replyToEventId, String text, {String? mentionsJson}) async {
    _check();
    final r = _toUtf8(roomId);
    final e = _toUtf8(replyToEventId);
    final t = _toUtf8(text);
    final mj = _toUtf8(mentionsJson ?? '');
    final op = 'send_reply:${_sendSeq++}';
    final o = _toUtf8(op);
    try {
      final start = _sendReplyStart(_handle, r, e, t, mj, o);
      if (start != 0) throw Exception(_lastFfiError('SendReply'));
    } finally { malloc.free(r); malloc.free(e); malloc.free(t); malloc.free(mj); malloc.free(o); }
    final data = await _pollSendJob(op, 'SendReply');
    return data['event_id']?.toString();
  }

  @override
  Future<void> setRoomName(
    String roomId, String name,
  ) async {
    _check();
    final r = _toUtf8(roomId); final n = _toUtf8(name);
    try {
      final result = _setRoomName(_handle, r, n);
      if (result != 0) throw Exception('Set room name failed');
    } finally {
      malloc.free(r); malloc.free(n);
    }
  }

  @override
  Future<void> leaveRoom(
    String roomId,
  ) async {
    _check();
    final r = _toUtf8(roomId);
    try {
      final result = _leaveRoom(_handle, r);
      if (result != 0) throw Exception('Leave room failed');
    } finally {
      malloc.free(r);
    }
  }

  @override
  Future<void> joinRoom(
    String roomId,
  ) async {
    _check();
    final address = _handle.address;
    final result =
        await _guardedOffIsolate(() => _joinRoomIsolate(address, roomId));
    if (result != 0) throw Exception('Join room failed');
  }

  /// The join waits for the server inside `block_on`; off the UI isolate like
  /// [_getEventIsolate], through static helpers only.
  static Future<int> _joinRoomIsolate(int address, String roomId) =>
      Isolate.run(() => _joinRoomInIsolate(address, roomId));

  static int _joinRoomInIsolate(int handleAddress, String roomId) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final call = lib.lookupFunction<_JoinRoomC, _JoinRoomDart>('barechat_join_room');
    final r = roomId.toNativeUtf8(allocator: malloc);
    try {
      return call(Pointer<Void>.fromAddress(handleAddress), r);
    } finally {
      malloc.free(r);
    }
  }

  @override
  Future<void> inviteUser(
    String roomId, String userId,
  ) async {
    _check();
    final r = _toUtf8(roomId); final u = _toUtf8(userId);
    try {
      final result = _inviteUser(_handle, r, u);
      if (result != 0) throw Exception('Invite failed');
    } finally {
      malloc.free(r); malloc.free(u);
    }
  }

  @override
  Future<void> kickUser(
    String roomId, String userId, {String? reason}
  ) async {
    _check();
    final r = _toUtf8(roomId); final u = _toUtf8(userId); final re = reason != null ? _toUtf8(reason) : nullptr;
    try {
      final result = _kickUser(_handle, r, u, re ?? nullptr);
      if (result != 0) throw Exception('Kick failed');
    } finally {
      malloc.free(r); malloc.free(u); if (re != nullptr) malloc.free(re);
    }
  }

  @override
  Future<void> banUser(
    String roomId, String userId, {String? reason}
  ) async {
    _check();
    final r = _toUtf8(roomId); final u = _toUtf8(userId); final re = reason != null ? _toUtf8(reason) : nullptr;
    try {
      final result = _banUser(_handle, r, u, re ?? nullptr);
      if (result != 0) throw Exception('Ban failed');
    } finally {
      malloc.free(r); malloc.free(u); if (re != nullptr) malloc.free(re);
    }
  }

  @override
  Future<void> unbanUser(
    String roomId, String userId,
  ) async {
    _check();
    final r = _toUtf8(roomId); final u = _toUtf8(userId);
    try {
      final result = _unbanUser(_handle, r, u);
      if (result != 0) throw Exception('Unban failed');
    } finally {
      malloc.free(r); malloc.free(u);
    }
  }

  @override
  Future<void> setDisplayName(
    String name,
  ) async {
    _check();
    final address = _handle.address;
    final result =
        await _guardedOffIsolate(() => _setDisplayNameIsolate(address, name));
    if (result != 0) throw Exception('Set display name failed');
  }

  /// The profile update goes to the server inside `block_on`; off the UI
  /// isolate like [_getEventIsolate], through static helpers only.
  static Future<int> _setDisplayNameIsolate(int address, String name) =>
      Isolate.run(() => _setDisplayNameInIsolate(address, name));

  static int _setDisplayNameInIsolate(int handleAddress, String name) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final call = lib.lookupFunction<_SetDisplayNameC, _SetDisplayNameDart>(
        'barechat_set_display_name');
    final n = name.toNativeUtf8(allocator: malloc);
    try {
      return call(Pointer<Void>.fromAddress(handleAddress), n);
    } finally {
      malloc.free(n);
    }
  }

  @override
  Future<void> changePassword(
    String oldPassword, String newPassword,
  ) async {
    _check();
    // Off the UI isolate: the call blocks on the network (two UIA round trips).
    final addr = _handle.address;
    final raw = await _guardedOffIsolate(() => Isolate.run(() {
      final lib = _tryLoadLibrary();
      if (lib == null) return <String>['-1', 'native core not available'];
      final free = lib.lookupFunction<_FreeStringC, _FreeStringDart>('barechat_free_string');
      final lastErr = lib.lookupFunction<_LastErrorC, _LastErrorDart>('barechat_last_error');
      final call = lib.lookupFunction<_ChangePasswordC, _ChangePasswordDart>('barechat_change_password');
      final h = Pointer<Void>.fromAddress(addr);
      final o = oldPassword.toNativeUtf8(); final n = newPassword.toNativeUtf8();
      try {
        final rc = call(h, o, n);
        var err = '';
        if (rc != 0) {
          final p = lastErr(h);
          if (p != nullptr) { err = p.toDartString(); free(p); }
        }
        return <String>['$rc', err];
      } finally {
        malloc.free(o); malloc.free(n);
      }
    }));
    if (raw[0] != '0') {
      throw Exception(raw[1].isEmpty ? 'Change password failed' : 'Change password failed: ${raw[1]}');
    }
  }

  /// REQ-AUTH-006: permanently deactivate the account server-side (Logout,
  /// above, only ends this device's session).
  @override
  Future<void> deactivateAccount(String password) async {
    _check();
    final p = _toUtf8(password);
    try {
      final result = _deactivateAccount(_handle, p);
      if (result != 0) throw Exception(_lastFfiError('Delete account'));
    } finally {
      malloc.free(p);
    }
  }

  /// REQ-AUTH-006: probe the homeserver's actual UIA requirement for
  /// deactivation before prompting for anything — see [DeactivateUiaInfo].
  /// `data['error']` is only ever a hard failure (not logged in, network
  /// error) when there's no `session` alongside it — a UIA-required
  /// response always carries `"error": null` (or a previous attempt's
  /// server message) next to real `session`/`flows` fields, which isn't a
  /// failure at all, so this can't just check `containsKey('error')`.
  @override
  Future<DeactivateUiaInfo> deactivateAccountUiaInfo() async {
    _check();
    final ptr = _deactivateAccountUiaInfo(_handle);
    final json = _fromUtf8(ptr);
    final data = jsonDecode(json) as Map<String, dynamic>;
    if (data['ok'] == true) return const DeactivateUiaInfo(ok: true);
    if (data['session'] == null) {
      throw Exception(data['error']?.toString() ?? 'Failed to check deactivation requirements');
    }
    return DeactivateUiaInfo(
      session: data['session'].toString(),
      flows: ((data['flows'] as List?) ?? const [])
          .map((f) => (f as List).map((s) => s.toString()).toList())
          .toList(),
      completed: ((data['completed'] as List?) ?? const []).map((s) => s.toString()).toList(),
    );
  }

  /// REQ-AUTH-006: complete deactivation with a specific UIA stage — see
  /// [DeactivateUiaInfo].
  @override
  Future<void> deactivateAccountWithAuth(Map<String, dynamic> authData) async {
    _check();
    final a = _toUtf8(jsonEncode(authData));
    try {
      final result = _deactivateAccountWithAuth(_handle, a);
      if (result != 0) throw Exception(_lastFfiError('Delete account'));
    } finally {
      malloc.free(a);
    }
  }

  /// REQ-AUTH-013: refresh the session's access token. `barechat_refresh_access_token`
  /// itself treats "no refresh token available" as a no-op success (rc 0),
  /// so this only ever throws on a genuine failure, never merely because a
  /// refresh token wasn't issued.
  @override
  Future<void> refreshAccessToken() async {
    _check();
    final result = _refreshAccessToken(_handle);
    if (result != 0) throw Exception(_lastFfiError('Refresh access token'));
  }

  @override
  Future<void> setRoomTopic(
    String roomId, String topic,
  ) async {
    _check();
    final r = _toUtf8(roomId); final t = _toUtf8(topic);
    try {
      final result = _setRoomTopic(_handle, r, t);
      if (result != 0) throw Exception('Set room topic failed');
    } finally {
      malloc.free(r); malloc.free(t);
    }
  }

  @override
  Future<void> setOwnAvatar(
    String mxcUrl,
  ) async {
    _check();
    final u = _toUtf8(mxcUrl);
    try {
      final result = _setOwnAvatar(_handle, u);
      if (result != 0) throw Exception('Set own avatar failed');
    } finally {
      malloc.free(u);
    }
  }

  @override
  Future<void> setAvatar(String roomId, String mxcUrl) async {
    _check();
    final r = _toUtf8(roomId);
    final u = _toUtf8(mxcUrl);
    try {
      final result = _setRoomAvatar(_handle, r, u);
      if (result != 0) throw Exception('Set avatar failed');
    } finally { malloc.free(r); malloc.free(u); }
  }

  /// REQ-AUTH-XXX (relogin-after-logout): best-effort delete of every file
  /// matrix-sdk wrote under [dbPath] (plus the at-rest-encryption marker)
  /// so a fresh login can re-create the store with the new account's
  /// identity. See the matching `barechat_wipe_store` in
  /// native/barechat_core/src/lib.rs. rc 1 means "empty path, nothing to
  /// wipe" — a no-op SUCCESS by the native contract, not a failure; only
  /// any other non-zero rc throws. (This override once lived hand-patched
  /// in the GENERATED file — check_gen.py is what noticed. It belongs here.)
  @override
  Future<void> wipeStore(String dbPath) async {
    _check();
    final p = _toUtf8(dbPath);
    try {
      final rc = _wipeStore(p);
      if (rc != 0 && rc != 1) throw Exception(_lastFfiError('Wipe store'));
    } finally {
      malloc.free(p);
    }
  }
// END_FFI_OVERRIDES_TPL
/// How long an authentication answer may stay empty before the wait is called
/// off, and how often it is asked in the meantime.
///
/// This loop used to have no bound at all: it asked the core every 100 ms and
/// waited forever for a payload that had not arrived. The screen that owns it
/// keeps a spinner up for exactly as long, so a core that never answers — a
/// request that never completed, a poll that kept returning an empty answer —
/// looked identical to a login that was merely slow: no error, nothing in any
/// log, and no way back. The sibling job wait a few lines up has always had a
/// bound and a timeout message; this one now has the same shape.
const authAnswerTimeout = Duration(seconds: 30);
const authPollInterval = Duration(milliseconds: 100);

/// Waits for a poll to produce an answer, and refuses to wait forever.
///
/// Throws with [action] named in the message when the answer stays empty past
/// [timeout], so the failure says which step gave up rather than leaving the
/// caller to hang.
Future<void> pollUntilSettled(
  Future<Map<String, dynamic>> Function() poll,
  String action, {
  Duration timeout = authAnswerTimeout,
  Duration interval = authPollInterval,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (true) {
    final data = await poll();
    if (data.containsKey('error')) {
      throw Exception('$action failed: ${data['error']}');
    }
    if (data.isNotEmpty) return;
    if (DateTime.now().isAfter(deadline)) {
      throw Exception('$action timed out after '
          '${timeout.inSeconds}s with no answer');
    }
    await Future<void>.delayed(interval);
  }
}
