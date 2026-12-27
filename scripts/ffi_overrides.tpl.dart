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
  Future<void> init({String? dbPath, required StoreKey storeKey}) async {
    _check();
    if (!await _storeFree(dbPath)) return;
    final path = dbPath?.toNativeUtf8(allocator: malloc) ?? nullptr;
    // Empty string, not nullptr, is the "no encryption" signal the Rust side
    // documents — decode_store_key treats both the same, but passing the
    // string keeps the two arguments symmetrical.
    final key = (storeKey.value ?? '').toNativeUtf8(allocator: malloc);
    try {
      // A second init on a backend that still holds a live handle must not
      // overwrite it: the old native client (Client, crypto flusher, tasks,
      // open store) would stay alive forever. Release it first, which also
      // closes its store before the new one opens.
      _releaseLiveHandle();
      _openPath = dbPath;
      _handle = _init(path, key);
      // No handle: the core refused the storage key it was given.
      if (_handle == nullptr) throw StateError('barechat_init refused');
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

  /// A failure that came as text (a blocking call's last-error text, or one read
  /// on a background isolate) as a [CoreError] carrying the kind the core gives
  /// it (barechat_error_kind). Dart never reads the Matrix errcode itself; a
  /// core without the symbol, or a text the core does not classify, gives an
  /// unclassified error.
  /// START_CORE_ERROR_OBSERVE
  /// purpose: Decode a core failure text into a [CoreError] carrying the core's
  /// `kind`, and observe a session-expired failure on the named call for
  /// perf-trace auth diagnosis. `call` is only set by the send/media bindings
  /// ('send'|'media'); the sync path is observed in sync_usecase.dart. Count-only:
  /// event name + param, never tokens, ids or message text.
  /// END_CORE_ERROR_OBSERVE
  CoreError _coreError(String text, {String? call}) {
    CoreErrorKind? kind;
    final t = _toUtf8(text);
    try {
      final ptr = _errorKind(t);
      if (ptr != nullptr) kind = CoreErrorKind.fromWire(_fromUtf8(ptr));
    } catch (_) {
      // not classified
    } finally {
      malloc.free(t);
    }
    if (call != null && kind == CoreErrorKind.sessionExpired) {
      PerfTrace.authEvent('auth_lost', param: call);
    }
    return CoreError(text, kind: kind);
  }

  /// REQ-CHAT-045: see MatrixBackend.resolveMentions. Pure core call: no
  /// handle, so it works whatever the session state.
  @override
  Future<Map<String, dynamic>> resolveMentions(String text, List<BCUser> members) async {
    final t = _toUtf8(text);
    final m = _toUtf8(jsonEncode([
      for (final u in members) {'user_id': u.userId, 'display_name': u.displayName},
    ]));
    try {
      final ptr = _resolveMentions(t, m);
      if (ptr == nullptr) throw Exception('resolve mentions failed');
      return decodeCoreJson(_fromUtf8(ptr)) as Map<String, dynamic>;
    } finally { malloc.free(t); malloc.free(m); }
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
      if (start != 0) throw _coreError(_lastFfiError('Login'));
    } finally { malloc.free(h); malloc.free(u); malloc.free(p); }
    await _awaitAuth('Login');
  }

  @override
  Future<void> register(String homeserver, String user, String password, {String? displayName}) async {
    _check();
    final h = _toUtf8(homeserver); final u = _toUtf8(user); final p = _toUtf8(password);
    try {
      final start = _register(_handle, h, u, p);
      if (start != 0) throw _coreError(_lastFfiError('Register'));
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
      if (start != 0) throw _coreError(_lastFfiError('Register'));
    } finally { malloc.free(h); malloc.free(u); malloc.free(p); malloc.free(a); }
    try {
      await _awaitAuth('Register');
    } catch (e) { _throwRegisterUia(e); }
  }

  /// Poll the background login/register task until it lands a ready Client on
  /// the handle. UI never blocks — the network call runs on the Rust tokio pool.
  Future<void> _awaitAuth(
    String action, {
    Future<Map<String, dynamic>> Function()? poll,
    DateTime Function()? now,
    Duration? interval,
  }) async {
    await pollUntilSettled(
      poll ??
          () async {
            final ptr = _authPoll(_handle);
            return jsonDecode(_fromUtf8(ptr)) as Map<String, dynamic>;
          },
      action,
      buildTimeout: authBuildTimeout,
      interval: interval ?? authPollInterval,
      now: now ?? DateTime.now,
    );
  }

  /// Test entry to [_awaitAuth] with a fake poll and clock, so a test covers
  /// the wiring (the build budget handed to the poll loop), not only the loop.
  @visibleForTesting
  Future<void> awaitAuthForTest(
    String action, {
    required Future<Map<String, dynamic>> Function() poll,
    required DateTime Function() now,
    Duration interval = const Duration(milliseconds: 1),
  }) =>
      _awaitAuth(action, poll: poll, now: now, interval: interval);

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
    // The server half waits on the network: off the UI isolate. What is left
    // for barechat_logout is closing the client.
    // With nobody logged in there is no session to end and nothing to wait for.
    final r = isLoggedIn
        ? await _i32OffUi('barechat_logout_remote', const [])
        : const ['-1'];
    // Disposed while the server was asked: the client is closed already, and
    // barechat_logout_remote forgot the persisted session.
    if (_handle != nullptr) _logout(_handle);
    if (r[0] == '1') {
      throw _coreError('Logout: the server did not end the session');
    }
  }

  // START_ROOM_SERVER_WRITES
  // purpose: Core calls that wait on the server (or the store) inside
  //   block_on. On a bad network each held the UI isolate for the whole round
  //   trip, so they run on a background isolate under the dispose guard.
  Future<void> _checkedOffUi(
      String symbol, List<Object> args, String failure) async {
    _check();
    final r = await _i32OffUi(symbol, args);
    if (r[0] != '0') throw _coreError(_isolateError(failure, r[1]));
  }

  /// A send that answers `{"event_id":...}`, off the UI isolate. A
  /// [RustSdkBackend.withLookup] stand-in for [symbol] is a closure over its
  /// caller's state and cannot be carried to another isolate: it answers here.
  Future<String?> _eventIdOffUi(String symbol, List<String> args,
      {String? lane}) async {
    _check();
    final address = _liveAddress;
    final fake = _fakeLookup?.call(symbol);
    return _eventIdOf(await _guardedOffIsolate(() => roomWrites.run(
        lane ?? RoomWriteQueue.laneOf(args),
        () async => fake != null
            ? _fakedStringCall(fake, args)
            : await _stringArgsIsolate(symbol, address, args))));
  }

  static String? _eventIdOf(String json) =>
      (decodeCoreJson(json) as Map<String, dynamic>)['event_id']?.toString();

  String _fakedStringCall(Function fake, List<String> args) {
    final ptrs = [for (final a in args) a.toNativeUtf8(allocator: malloc)];
    try {
      final out = Function.apply(fake, [_handle, ...ptrs]) as Pointer<Utf8>;
      if (out == nullptr) return '';
      final s = out.toDartString();
      _freeString(out);
      return s;
    } finally {
      ptrs.forEach(malloc.free);
    }
  }

  @override
  Future<void> refreshAccessToken() => _checkedOffUi(
      'barechat_refresh_access_token', const [], 'Refresh access token');

  @override
  Future<void> clearMessageCache(String roomId) => _checkedOffUi(
      'barechat_clear_message_cache', [roomId], 'ClearMessageCache');

  @override
  Future<void> discardRoomKey(String roomId) => _checkedOffUi(
      'barechat_discard_room_key', [roomId], 'DiscardRoomKey');

  @override
  Future<void> setIsDirect(String roomId, int isDirect) => _checkedOffUi(
      'barechat_set_is_direct', [roomId, isDirect], 'SetIsDirect');

  @override
  Future<void> setRoomArchived(String roomId, bool isArchived) =>
      _checkedOffUi('barechat_set_room_archived',
          [roomId, isArchived ? 1 : 0], 'SetRoomArchived');

  @override
  Future<void> sendPollResponse(
          String roomId, String pollEventId, List<String> answerIds) =>
      _checkedOffUi('barechat_send_poll_response',
          [roomId, pollEventId, jsonEncode(answerIds)], 'Send poll response');

  @override
  Future<String?> sendCallEvent(
          String roomId, String eventType, String contentJson) =>
      // Calls keep their own order (invite, candidates, hang-up) and never
      // wait behind the room's slower writes.
      _eventIdOffUi(
          'barechat_send_call_event', [roomId, eventType, contentJson],
          lane: '$roomId call');

  @override
  Future<String?> sendBeaconUpdate(
          String roomId, String beaconInfoEventId, String geoUri) =>
      _eventIdOffUi('barechat_send_beacon_update',
          [roomId, beaconInfoEventId, geoUri]);

  @override
  Future<String?> stopLocationBeacon(String roomId) =>
      _eventIdOffUi('barechat_stop_location_beacon', [roomId]);

  @override
  Future<String?> startLocationBeacon(
      String roomId, String description, int timeoutMs) async {
    _check();
    final address = _liveAddress;
    return _eventIdOf(await _guardedOffIsolate(() => roomWrites.run(
        roomId,
        () => _startBeaconIsolate(address, roomId, description, timeoutMs))));
  }

  static Future<String> _startBeaconIsolate(
          int address, String roomId, String description, int timeoutMs) =>
      Isolate.run(() =>
          _startBeaconInIsolate(address, roomId, description, timeoutMs));

  static String _startBeaconInIsolate(
      int handleAddress, String roomId, String description, int timeoutMs) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final start = lib.lookupFunction<
        Pointer<Utf8> Function(
            Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Int32),
        Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>,
            int)>('barechat_start_location_beacon');
    final freeString =
        lib.lookupFunction<_FreeStringC, _FreeStringDart>('barechat_free_string');
    final room = roomId.toNativeUtf8(allocator: malloc);
    final text = description.toNativeUtf8(allocator: malloc);
    try {
      final out = start(
          Pointer<Void>.fromAddress(handleAddress), room, text, timeoutMs);
      if (out == nullptr) return '';
      final s = out.toDartString();
      freeString(out);
      return s;
    } finally {
      malloc.free(room);
      malloc.free(text);
    }
  }
  // END_ROOM_SERVER_WRITES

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
    // Read before the call is queued: a released handle fails here.
    final address = handle == nullptr ? _liveAddress : handle.address;
    return _guardedOffIsolate(
        () => Isolate.run(() => _ownProfileFieldInIsolate(which, address)));
  }
  /// The handle for a call that acts for the person, or a failure the caller
  /// reports: after an account switch or a sign-out released it, the action is
  /// not done.
  Pointer<Void> get _liveHandle {
    if (_handle == nullptr) throw const SessionClosedError();
    return _handle;
  }

  /// The only way a call off this isolate gets the handle. An account switch
  /// releases the handle while the screens of the account that is leaving can
  /// still start a read: such a call fails here as any core call does, it never
  /// reaches the core with a null pointer. Every caller takes the address and
  /// enters [_guardedOffIsolate] with no await between, so a release that comes
  /// later waits for the call (no use after free).
  int get _liveAddress {
    return _liveHandle.address;
  }

  /// Runs a background FFI read under the dispose guard: a [dispose] that
  /// arrives while it is inside the core waits for it (see
  /// [_ownProfileReadsInFlight]).
  Future<T> _guardedOffIsolate<T>(Future<T> Function() run) async {
    _busyBackends.add(this);
    _ownProfileReadsInFlight++;
    try {
      return await run();
    } finally {
      if (--_ownProfileReadsInFlight == 0) _readsDrained();
    }
  }
  /// A core call of the shape `String f(handle)` on a short-lived isolate, under
  /// the dispose guard, timed as `bg:<name>` (see [PerfTrace.background]).
  /// Returns the JSON text, '' when the core answered nothing.
  Future<String> _stringCallOffUi(String symbol) async {
    final address = _liveAddress;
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

  /// purpose: Read one core `String f(handle)` getter off the UI isolate,
  ///   so `barechat_sync_poll`, `barechat_startup_progress` and
  ///   `barechat_sync_state` never park the UI thread on the sync lock.
  ///   All three take only a handle and return a UTF-8 JSON C string.
  static String _readStringIsolate(String symbol, int handleAddress) {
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

  static Future<String> _syncPollIsolate(int address) =>
      Isolate.run(() => _readStringIsolate('barechat_sync_poll', address));

  static Future<String> _startupProgressIsolate(int address) =>
      Isolate.run(() => _readStringIsolate('barechat_startup_progress', address));

  static Future<String> _syncStateIsolate(int address) =>
      Isolate.run(() => _readStringIsolate('barechat_sync_state', address));
  String? _chatListJson;
  Map<String, dynamic>? _chatListAnswer;

  /// purpose: [chatListState], answered at once: the core's chat list for this
  ///   account, read straight from its model (a memory read under a short lock,
  ///   no network). The chat list screen draws from it and needs the answer
  ///   in the same frame, which the Future of [chatListState] cannot give.
  ///   Throws [CoreError] on `{"ok":false,...}` or a null handle.
  Map<String, dynamic> chatListStateNow(String configJson) {
    _check();
    final cfg = _toUtf8(configJson);
    try {
      final ptr = _chatListState(_handle, cfg);
      final json = _fromUtf8(ptr);
      // The core hands out the same answer until its list changes: decoding it
      // again is work on the UI isolate for nothing.
      if (json == _chatListJson) return _chatListAnswer!;
      final answer = decodeCoreJson(json, what: 'chat_list_state') as Map<String, dynamic>;
      _chatListJson = json;
      return _chatListAnswer = answer;
    } finally {
      malloc.free(cfg);
    }
  }
  /// purpose: The chat list for a given row list, computed by the core with no
  ///   account behind it: `rowsJson` is a JSON array of room rows (the
  ///   `getRooms` shape), `ownUser` the signed-in user id ('' = none),
  ///   `configJson` a ChatListConfig. Needs no backend instance and no handle,
  ///   only the loaded library. Throws [CoreError] when the core answers
  ///   `{"ok":false,"error":...}`, [UnsupportedError] without the library.
  static Map<String, dynamic> chatListCompute(
      String rowsJson, String ownUser, String configJson) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final freeString =
        lib.lookupFunction<_FreeStringC, _FreeStringDart>('barechat_free_string');
    final compute = lib.lookupFunction<_ChatListComputeC, _ChatListComputeDart>(
        'barechat_chat_list_compute');
    final rows = rowsJson.toNativeUtf8(allocator: malloc);
    final own = ownUser.toNativeUtf8(allocator: malloc);
    final cfg = configJson.toNativeUtf8(allocator: malloc);
    try {
      final ptr = compute(rows, own, cfg);
      if (ptr == nullptr) throw StateError('chat_list_compute returned null');
      final json = ptr.toDartString();
      freeString(ptr);
      return decodeCoreJson(json, what: 'chat_list_compute') as Map<String, dynamic>;
    } finally {
      malloc.free(rows);
      malloc.free(own);
      malloc.free(cfg);
    }
  }
  /// purpose: Which of the timeline events the user sees, decided by the core.
  ///   `eventsJson` is a JSON array of events (id, sender_id, body,
  ///   message_type, event_type, redacted, content), `configJson` a
  ///   TimelineViewConfig, `ownUser` the signed-in user id. Returns the visible
  ///   ids in input order. Needs no backend instance, only the loaded library.
  ///   Throws [CoreError] on `{"error":...}`, [UnsupportedError] without the library.
  static List<String> timelineVisibleIds(
      String eventsJson, String configJson, String ownUser) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final freeString =
        lib.lookupFunction<_FreeStringC, _FreeStringDart>('barechat_free_string');
    final fn = lib.lookupFunction<_TimelineVisibleIdsC, _TimelineVisibleIdsDart>(
        'barechat_timeline_visible_ids');
    final ev = eventsJson.toNativeUtf8(allocator: malloc);
    final cfg = configJson.toNativeUtf8(allocator: malloc);
    final own = ownUser.toNativeUtf8(allocator: malloc);
    try {
      final ptr = fn(ev, cfg, own);
      if (ptr == nullptr) throw StateError('timeline_visible_ids returned null');
      final json = ptr.toDartString();
      freeString(ptr);
      return (decodeCoreJson(json, what: 'timeline_visible_ids') as List)
          .cast<String>();
    } finally {
      malloc.free(ev);
      malloc.free(cfg);
      malloc.free(own);
    }
  }
  /// purpose: The core's auto-paging decision. `input` carries visible_before,
  ///   visible_after, pages_without_visible, can_scroll, has_more; the answer is
  ///   `{"page": bool, "stop": "no_more_history"|"can_scroll"|"no_visible"|null}`.
  ///   Throws [CoreError] on `{"error":...}`, [UnsupportedError] without the library.
  static Map<String, dynamic> timelinePageMore(Map<String, dynamic> input) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final freeString =
        lib.lookupFunction<_FreeStringC, _FreeStringDart>('barechat_free_string');
    final fn = lib.lookupFunction<_TimelinePageMoreC, _TimelinePageMoreDart>(
        'barechat_timeline_page_more');
    final arg = jsonEncode(input).toNativeUtf8(allocator: malloc);
    try {
      final ptr = fn(arg);
      if (ptr == nullptr) throw StateError('timeline_page_more returned null');
      final json = ptr.toDartString();
      freeString(ptr);
      return decodeCoreJson(json, what: 'timeline_page_more') as Map<String, dynamic>;
    } finally {
      malloc.free(arg);
    }
  }
  /// purpose: The order of event ids, decided by the core (barechat_order_events).
  ///   `entries` are `{id, ts, group?}`; the answer maps each group ('' when an
  ///   entry has none) to its ids, oldest first (ties: input position), a
  ///   repeated id once at its first position. Needs no backend instance, only
  ///   the loaded library. Throws [CoreError] on `{"error":...}`,
  ///   [UnsupportedError] without the library.
  static Map<String, List<String>> orderEvents(List<Map<String, Object?>> entries) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final freeString =
        lib.lookupFunction<_FreeStringC, _FreeStringDart>('barechat_free_string');
    final fn = lib.lookupFunction<_OrderEventsC, _OrderEventsDart>(
        'barechat_order_events');
    final arg = jsonEncode(entries).toNativeUtf8(allocator: malloc);
    try {
      final ptr = fn(arg);
      if (ptr == nullptr) throw StateError('order_events returned null');
      final json = ptr.toDartString();
      freeString(ptr);
      final groups = (decodeCoreJson(json, what: 'order_events')
          as Map<String, dynamic>)['groups'] as Map<String, dynamic>;
      return {for (final e in groups.entries) e.key: (e.value as List).cast<String>()};
    } finally {
      malloc.free(arg);
    }
  }
  /// purpose: The busiest senders, decided by the core (barechat_top_senders).
  ///   `events` are `{sender, event_type, message_type}`; the core skips
  ///   reactions, events without a message type, empty senders and [me].
  ///   Returns `(sender, count)` pairs, most messages first, equal counts: the
  ///   sender seen first in [events] first, at most [limit] of them. Throws
  ///   [CoreError] on `{"error":...}`, [UnsupportedError] without the library.
  static List<(String, int)> topSenders(
      List<Map<String, Object?>> events, String me, {int? limit}) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final freeString =
        lib.lookupFunction<_FreeStringC, _FreeStringDart>('barechat_free_string');
    final fn = lib.lookupFunction<_TopSendersC, _TopSendersDart>(
        'barechat_top_senders');
    final arg = jsonEncode({'me': me, 'limit': ?limit, 'events': events})
        .toNativeUtf8(allocator: malloc);
    try {
      final ptr = fn(arg);
      if (ptr == nullptr) throw StateError('top_senders returned null');
      final json = ptr.toDartString();
      freeString(ptr);
      final top = (decodeCoreJson(json, what: 'top_senders')
          as Map<String, dynamic>)['top'] as List;
      return [
        for (final p in top) ((p as List)[0] as String, p[1] as int),
      ];
    } finally {
      malloc.free(arg);
    }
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

  /// Order of the server writes of each room (see [RoomWriteQueue]).
  @visibleForTesting
  final roomWrites = RoomWriteQueue();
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
  /// Handles replaced by a second [init]/[initOffUi] while background reads
  /// were still inside the core on them; destroyed when the last read ends.
  final List<(Pointer<Void>, String?)> _retiredHandles = [];

  /// Destroys the live handle and clears it, so a new one can take its place.
  /// With background reads in flight the destroy waits for them (same rule as
  /// [dispose]), never freeing a handle a call is still using.
  void _releaseLiveHandle() {
    final old = _handle;
    if (old == nullptr) return;
    _handle = nullptr;
    // The deferred dispose (if any) was about this handle: it is handled here.
    _disposeDeferred = false;
    if (_ownProfileReadsInFlight > 0) {
      _retiredHandles.add((old, _openPath));
    } else {
      _destroy(old);
    }
  }

  // START_STORE_CLOSED
  /// The store this backend was last opened on.
  String? _openPath;
  /// Backends with calls inside the core: a destroy they were asked for is
  /// still to come, and the core does not know of it yet.
  static final _busyBackends = <RustSdkBackend>{};
  Completer<void>? _drained;

  bool _closing(String? path) =>
      _retiredHandles.any((h) => path == null || h.$2 == path) ||
      ((_destroyed || _disposeDeferred) &&
          (path == null || _openPath == path));

  /// purpose: Resolves once the store at [dbPath] (null: every store) that its
  ///   owner released is really closed: the deferred destroys have run and the
  ///   core's closing threads have finished. Never blocks the UI isolate.
  ///   Await it before opening the store again or deleting its directory.
  static Future<void> storeClosed(String? dbPath) async {
    await _callsEnded(dbPath);
    await _waitTeardownIsolate(dbPath ?? '');
  }

  /// The part of [storeClosed] the core cannot know of: calls still inside it
  /// hold back a destroy. A closing it was told of the core waits for itself,
  /// in its own opening of the store.
  static Future<void> _callsEnded(String? dbPath) async {
    while (true) {
      final closing =
          _busyBackends.where((b) => b._closing(dbPath)).toList();
      if (closing.isEmpty) break;
      await Future.wait(
          [for (final b in closing) (b._drained ??= Completer<void>()).future]);
    }
  }

  /// purpose: Before this backend opens the store at [dbPath]: lets go of what
  ///   it holds and waits until no call is still inside a client of that
  ///   store. Such a client writes to it, and the core then fails to open it
  ///   ("database is locked"), which reads as an account that is signed out.
  /// output: false when the backend was disposed meanwhile: open nothing.
  /// sideEffects: an init after dispose() brings the backend back to life, so
  ///   a later dispose() destroys the new handle instead of returning early.
  Future<bool> _storeFree(String? dbPath) async {
    _releaseLiveHandle();
    _destroyed = false;
    if (dbPath == null || dbPath.isEmpty) return true;
    await _callsEnded(dbPath);
    return !_destroyed && !_disposeDeferred;
  }

  static Future<void> _waitTeardownIsolate(String dbPath) => Isolate.run(() {
        final lib = _tryLoadLibrary();
        if (lib == null) return;
        final wait = lib.lookupFunction<_WaitTeardownC, _WaitTeardownDart>(
            'barechat_wait_teardown');
        final p = dbPath.toNativeUtf8(allocator: malloc);
        try {
          wait(p);
        } finally {
          malloc.free(p);
        }
      });
  // END_STORE_CLOSED

  /// The last in-flight background read ended: run what was held back for it.
  void _readsDrained() {
    _busyBackends.remove(this);
    for (final (h, _) in _retiredHandles) {
      _destroy(h);
    }
    _retiredHandles.clear();
    if (_disposeDeferred) {
      _disposeDeferred = false;
      if (!_destroyed) {
        _destroyed = true;
        if (_handle != nullptr) _destroy(_handle);
        _handle = nullptr;
      }
    }
    _drained?.complete();
    _drained = null;
  }

  @visibleForTesting
  Future<T> guardedReadForTest<T>(Future<T> Function() run) =>
      _guardedOffIsolate(run);
  @visibleForTesting
  int get retiredHandleCountForTest => _retiredHandles.length;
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
  Future<void> initOffUi({
    String? dbPath,
    required StoreKey storeKey,
  }) async {
    _check();
    if (!await _storeFree(dbPath)) return;
    // Same rule as [init]: never overwrite a live handle.
    _releaseLiveHandle();
    _openPath = dbPath;
    final address = await _initIsolate(dbPath, storeKey.value ?? '');
    if (_destroyed) {
      // Disposed while the core was opening: free what it just made.
      if (address != 0) _destroy(Pointer<Void>.fromAddress(address));
      return;
    }
    _handle = Pointer<Void>.fromAddress(address);
    if (address == 0) throw StateError('barechat_init refused');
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
    _check();
    final address = _liveAddress;
    final json = await _guardedOffIsolate(() =>
        _stringArgsIsolate('barechat_get_devices', address, [userId]));
    final data = decodeCoreJson(json);
    if (data is List) return data.map((d) => BCDevice.fromJson(d as Map<String, dynamic>)).toList();
    return [];
  }
  /// purpose: The account's push-rule verdict for one event, evaluated by the
  ///   core on a background isolate (it may fetch the event). Throws
  ///   [CoreError] when the core answers with an error.
  @override
  Future<EventNotifyActions> eventNotifyActions(String roomId, String eventId) async {
    _check();
    final address = _liveAddress;
    final json = await _guardedOffIsolate(() => _stringArgsIsolate(
        'barechat_event_notify_actions', address, [roomId, eventId]));
    final r = EventNotifyActions.fromJson(decodeCoreJson(json));
    if (r == null) throw Exception('event_notify_actions: unreadable answer');
    return r;
  }
  /// A `String f(handle, args...)` core call off the UI isolate: the core's
  /// answer, '' for a null pointer. Static, so the isolate message carries
  /// no `this` and no DynamicLibrary (see [_stringCallIsolate]).
  static Future<String> _stringArgsIsolate(
          String symbol, int address, List<String> args) =>
      Isolate.run(
          () => _stringCallArgsInIsolate(address, symbol, args) ?? '');

  /// An `int f(handle, args...)` core call (0 is success) off the UI isolate,
  /// with the core's last-error text, read on the same isolate right after the
  /// call and only when the code is not zero. Result `[code, error]`. An
  /// argument is a [String] (passed as a C string) or an [int] (passed as a C
  /// int); the shape of the list picks the native signature.
  static Future<List<String>> _i32ArgsIsolate(
          String symbol, int address, List<Object> args) =>
      Isolate.run(() => _i32ArgsInIsolate(symbol, address, args));

  static List<String> _i32ArgsInIsolate(
      String symbol, int handleAddress, List<Object> args) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final handle = Pointer<Void>.fromAddress(handleAddress);
    final shape = args.map((a) => a is int ? 'i' : 's').join();
    final ptrs = [
      for (final a in args)
        if (a is String) a.toNativeUtf8(allocator: malloc)
    ];
    try {
      final int rc;
      switch (shape) {
        case '':
          rc = lib.lookupFunction<Int32 Function(Pointer<Void>),
              int Function(Pointer<Void>)>(symbol)(handle);
        case 'i':
          rc = lib.lookupFunction<_HoldUnqueuedMediaC,
              _HoldUnqueuedMediaDart>(symbol)(handle, args[0] as int);
        case 's':
          rc = lib.lookupFunction<_DeleteDeviceC, _DeleteDeviceDart>(symbol)(
              handle, ptrs[0]);
        case 'ss':
          rc = lib.lookupFunction<_RenameDeviceC, _RenameDeviceDart>(symbol)(
              handle, ptrs[0], ptrs[1]);
        case 'sss':
          rc = lib.lookupFunction<
              Int32 Function(
                  Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>),
              int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>,
                  Pointer<Utf8>)>(symbol)(handle, ptrs[0], ptrs[1], ptrs[2]);
        case 'ssss':
          rc = lib.lookupFunction<_ConfirmPasswordResetC,
              _ConfirmPasswordResetDart>(symbol)(
              handle, ptrs[0], ptrs[1], ptrs[2], ptrs[3]);
        case 'si':
          rc = lib.lookupFunction<_SetRoomFavouriteC, _SetRoomFavouriteDart>(
              symbol)(handle, ptrs[0], args[1] as int);
        case 'ssi':
          rc = lib.lookupFunction<_SetUserPowerLevelC, _SetUserPowerLevelDart>(
              symbol)(handle, ptrs[0], ptrs[1], args[2] as int);
        case 'sii':
          rc = lib.lookupFunction<_UnmuteRoomC, _UnmuteRoomDart>(symbol)(
              handle, ptrs[0], args[1] as int, args[2] as int);
        default:
          throw ArgumentError('unsupported shape "$shape"');
      }
      var error = '';
      if (rc != 0) {
        try {
          // Best effort, like _lastFfiError: a failure here costs the detail
          // of the message, never the refusal itself.
          final lastError = lib.lookupFunction<_LastErrorC, _LastErrorDart>(
              'barechat_last_error');
          final freeString = lib.lookupFunction<_FreeStringC, _FreeStringDart>(
              'barechat_free_string');
          final ptr = lastError(handle);
          if (ptr != nullptr) {
            error = ptr.toDartString();
            freeString(ptr);
          }
        } catch (_) {}
      }
      return <String>['$rc', error];
    } finally {
      for (final p in ptrs) {
        malloc.free(p);
      }
    }
  }

  /// The core's last-error text for [handle], read on the isolate that made
  /// the call. Best effort, like _lastFfiError: a failure here costs the
  /// detail of the message, never the refusal itself. '' when there is none.
  static String _readLastErrorInIsolate(DynamicLibrary lib, Pointer<Void> handle) {
    try {
      final lastError =
          lib.lookupFunction<_LastErrorC, _LastErrorDart>('barechat_last_error');
      final freeString = lib.lookupFunction<_FreeStringC, _FreeStringDart>(
          'barechat_free_string');
      final ptr = lastError(handle);
      if (ptr == nullptr) return '';
      final error = ptr.toDartString();
      freeString(ptr);
      return error;
    } catch (_) {
      return '';
    }
  }

  /// [_lastFfiError]'s wording for an error text already read on the
  /// background isolate.
  String _isolateError(String action, String raw) =>
      raw.isEmpty ? '$action failed' : '$action failed: $raw';

  /// Key backup state and enabling it: both wait on the server inside the core.
  @override
  Future<String> backupState() async {
    _check();
    final address = _liveAddress;
    return _guardedOffIsolate(
        () => _stringArgsIsolate('barechat_backup_state', address, const []));
  }

  @override
  Future<void> enableBackup() async {
    _check();
    final address = _liveAddress;
    final r = await _guardedOffIsolate(
        () => _i32ArgsIsolate('barechat_enable_backup', address, const []));
    if (r[0] != '0') throw Exception('Backup enable failed');
  }

  @override
  Future<void> deleteDeviceWithPassword(String deviceId, String password) async {
    _check();
    final address = _liveAddress;
    final r = await _guardedOffIsolate(() => _i32ArgsIsolate(
        'barechat_delete_device_with_password', address, [deviceId, password]));
    if (r[0] != '0') throw _coreError(_isolateError('Delete device', r[1]));
  }

  @override
  Future<void> renameDevice(String deviceId, String displayName) async {
    _check();
    final address = _liveAddress;
    final r = await _guardedOffIsolate(() => _i32ArgsIsolate(
        'barechat_rename_device', address, [deviceId, displayName]));
    if (r[0] != '0') throw _coreError(_isolateError('Rename device', r[1]));
  }
  /// The server is asked for its SSO redirect inside the core: off the UI isolate.
  @override Future<String> getSsoUrl(String homeserver, String redirectUrl) async {
    _check();
    final address = _liveAddress;
    final s = await _guardedOffIsolate(() => _stringArgsIsolate(
        'barechat_get_sso_url', address, [homeserver, redirectUrl]));
    if (s.contains('error')) throw Exception(s);
    return s;
  }
  /// Builds the UIA stage fallback web URL inside the core (pure string
  /// construction, no network) — REQ-ARCH-001 core-bypass migration.
  @override Future<String> uiaFallbackUrl(String homeserver, String stage, String session) async {
    _check();
    final address = _liveAddress;
    final s = await _guardedOffIsolate(() => _stringArgsIsolate(
        'barechat_uia_fallback_url', address, [homeserver, stage, session]));
    if (s.contains('error')) throw Exception(s);
    return s;
  }
  @override Future<void> loginWithToken(String homeserver, String loginToken) async {
    _check(); final h = _toUtf8(homeserver); final t = _toUtf8(loginToken);
    try {
      final start = _loginWithToken(_handle, h, t);
      if (start != 0) throw _coreError(_lastFfiError('Login'));
    } finally { malloc.free(h); malloc.free(t); }
    await _awaitAuth('Login');
  }
  @override Future<void> loginWithAccessToken(String homeserver, String userId, String deviceId, String accessToken) async {
    _check(); final h = _toUtf8(homeserver); final u = _toUtf8(userId); final d = _toUtf8(deviceId); final t = _toUtf8(accessToken);
    try {
      final start = _loginWithAccessToken(_handle, h, u, d, t);
      if (start != 0) throw _coreError(_lastFfiError('Login'));
    } finally { malloc.free(h); malloc.free(u); malloc.free(d); malloc.free(t); }
    await _awaitAuth('Login');
  }
  @override Future<String> discoverHomeserver(String input) async {
    _check(); final i = _toUtf8(input);
    // REQ-ROOM-046: own job slot per call, so overlapping calls never share one.
    final jobOp = _jobSlotId('discover_homeserver'); final jo = _toUtf8(jobOp);
    try {
      final start = _discoverHomeserver(_handle, i, jo);
      if (start != 0) throw _coreError(_lastFfiError('Discover homeserver'));
    } finally { malloc.free(i); malloc.free(jo); }
    final data = await _awaitJob(jobOp, action: 'Discover homeserver');
    return data['homeserver']?.toString() ?? '';
  }
  @override Future<Map<String, String>> requestPasswordReset(String homeserver, String email) async {
    _check(); final h = _toUtf8(homeserver); final e = _toUtf8(email);
    final jobOp = _jobSlotId('request_password_reset'); final jo = _toUtf8(jobOp);
    try {
      final start = _requestPasswordReset(_handle, h, e, jo);
      if (start != 0) throw _coreError(_lastFfiError('Request password reset'));
    } finally { malloc.free(h); malloc.free(e); malloc.free(jo); }
    final data = await _awaitJob(jobOp, action: 'Request password reset');
    return {'sid': data['sid']?.toString() ?? '', 'client_secret': data['client_secret']?.toString() ?? ''};
  }
  @override Future<Map<String, String>> resendPasswordReset(String homeserver, String email, String clientSecret, int sendAttempt) async {
    _check(); final h = _toUtf8(homeserver); final e = _toUtf8(email); final c = _toUtf8(clientSecret);
    final jobOp = _jobSlotId('resend_password_reset'); final jo = _toUtf8(jobOp);
    try {
      final start = _resendPasswordReset(_handle, h, e, c, sendAttempt, jo);
      if (start != 0) throw _coreError(_lastFfiError('Resend password reset'));
    } finally { malloc.free(h); malloc.free(e); malloc.free(c); malloc.free(jo); }
    final data = await _awaitJob(jobOp, action: 'Resend password reset');
    return {'sid': data['sid']?.toString() ?? '', 'client_secret': data['client_secret']?.toString() ?? ''};
  }
  @override Future<Map<String, String>> requestRegistrationTokenEmail(String homeserver, String email, int sendAttempt) async {
    _check(); final h = _toUtf8(homeserver); final e = _toUtf8(email);
    final jobOp = _jobSlotId('reg_token_email'); final jo = _toUtf8(jobOp);
    try {
      final start = _requestRegistrationTokenEmail(_handle, h, e, sendAttempt, jo);
      if (start != 0) throw _coreError(_lastFfiError('Request registration code'));
    } finally { malloc.free(h); malloc.free(e); malloc.free(jo); }
    final data = await _awaitJob(jobOp, action: 'Request registration code');
    return {
      'sid': data['sid']?.toString() ?? '',
      'client_secret': data['client_secret']?.toString() ?? '',
      'submit_url': data['submit_url']?.toString() ?? '',
    };
  }
  @override Future<Map<String, String>> requestRegistrationTokenMsisdn(String homeserver, String country, String phoneNumber, int sendAttempt) async {
    _check(); final h = _toUtf8(homeserver); final c = _toUtf8(country); final p = _toUtf8(phoneNumber);
    final jobOp = _jobSlotId('reg_token_msisdn'); final jo = _toUtf8(jobOp);
    try {
      final start = _requestRegistrationTokenMsisdn(_handle, h, c, p, sendAttempt, jo);
      if (start != 0) throw _coreError(_lastFfiError('Request registration code'));
    } finally { malloc.free(h); malloc.free(c); malloc.free(p); malloc.free(jo); }
    final data = await _awaitJob(jobOp, action: 'Request registration code');
    return {
      'sid': data['sid']?.toString() ?? '',
      'client_secret': data['client_secret']?.toString() ?? '',
      'submit_url': data['submit_url']?.toString() ?? '',
    };
  }
@override Future<void> knockRoom(String roomIdOrAlias, {String? reason}) async {
    _check();
    final address = _liveAddress;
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
@override Future<void> reportContent(String roomId, String eventId, {String? reason}) async {
    _check();
    final address = _liveAddress;
    final res = await _guardedOffIsolate(
        () => _reportContentIsolate(address, roomId, eventId, reason ?? ''));
    if (res != 0) throw const ReportFailed();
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
    final address = _liveAddress;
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
    final address = _liveAddress;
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
    final address = _liveAddress;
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
      if (start != 0) throw _coreError(_lastFfiError('SendStateEvent'), call: 'send');    } finally { malloc.free(r); malloc.free(t); malloc.free(k); malloc.free(c); malloc.free(o); }
    final data = await _pollSendJob(op, 'SendStateEvent');
    return data['event_id']?.toString();
  }

  // local-history: see MatrixBackend.getReadUpTo.
  @override
  Future<Map<String, dynamic>> getReadUpTo(String roomId) async {
    _check();
    // Reads the room's receipts and event cache inside block_on: off the UI
    // isolate, so a busy store never holds a frame.
    final address = _liveAddress;
    final json = await _guardedOffIsolate(() =>
        _stringArgsIsolate('barechat_get_read_up_to', address, [roomId]));
    if (json.isEmpty) throw Exception('read up to failed');
    return jsonDecode(json) as Map<String, dynamic>;
  }

  // REQ-CHAT-013: per-recipient read receipts for a "Message Info" sheet.
  @override
  Future<List<Map<String, dynamic>>> getReceipts(String roomId, String eventId) async {
    _check();
    if (_handle == nullptr) return const [];
    final address = _liveAddress;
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
        case 3:
          out = lib.lookupFunction<_GetThreadRelationsC, _GetThreadRelationsDart>(
              symbol)(handle, ptrs[0], ptrs[1], ptrs[2]);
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

  /// The replies of a thread root from the server (relations endpoint, rel
  /// type m.thread), one page. [from] is the previous page's `next_batch`.
  /// Run off the UI isolate: the core waits on the server. A core error
  /// (`{"error": ...}`) throws.
  @override
  Future<BCThreadPage> getThreadRelations(String roomId, String threadRootId,
      {String? from}) async {
    _check();
    final address = _liveAddress;
    final json = await _guardedOffIsolate(() => _stringArgsIsolate(
        'barechat_get_thread_relations', address, [roomId, threadRootId, from ?? '']));
    final data = decodeCoreJson(json);
    return BCThreadPage.fromJson(data is Map<String, dynamic> ? data : const {});
  }

  /// Cancels an own message that is still in the core's send queue, by its
  /// transaction id. The core takes the queue lock and edits the stored
  /// requests inside the call, so it runs off the UI isolate. Returns the
  /// core's outcome word: `aborted`, `already_sent` or `not_found`. A core
  /// error (`{"error": ...}`) throws.
  @override
  Future<String> abortPendingSend(String roomId, String txnId) async {
    _check();
    final address = _liveAddress;
    final json = await _guardedOffIsolate(() => _stringArgsIsolate(
        'barechat_abort_pending_send', address, [roomId, txnId]));
    final data = decodeCoreJson(json);
    final outcome = data is Map<String, dynamic> ? data['outcome'] : null;
    if (outcome is! String) {
      throw Exception('AbortPendingSend failed: unexpected answer');
    }
    return outcome;
  }

  /// Sends a wedged own message again, by transaction id (the pending entry's
  /// `can_retry` is the core's go-ahead). Runs off the UI isolate: the core
  /// waits on the send queue. Returns the core's result word: `retried`,
  /// `not_wedged`, `not_found` or `bytes_gone`. A core error
  /// (`{"error": ...}`) throws.
  @override
  Future<String> retryPendingSend(String roomId, String txnId) async {
    _check();
    final address = _liveAddress;
    final json = await _guardedOffIsolate(() => _stringArgsIsolate(
        'barechat_retry_pending_send', address, [roomId, txnId]));
    final data = decodeCoreJson(json);
    final result = data is Map<String, dynamic> ? data['result'] : null;
    if (result is! String) {
      throw Exception('RetryPendingSend failed: unexpected answer');
    }
    return result;
  }

  /// Cancels an own attachment send that is still uploading or queued (see
  /// [MatrixBackend.cancelSend]). The core takes the queue lock and edits the
  /// stored requests inside the call, so it runs off the UI isolate. A core
  /// error (`{"error": ...}`) throws.
  @override
  Future<bool> cancelSend(String roomId, String localId) async {
    _check();
    final address = _liveAddress;
    final json = await _guardedOffIsolate(() => _stringArgsIsolate(
        'barechat_cancel_send', address, [roomId, localId]));
    final data = decodeCoreJson(json);
    final cancelled = data is Map<String, dynamic> ? data['cancelled'] : null;
    if (cancelled is! bool) {
      throw Exception('CancelSend failed: unexpected answer');
    }
    return cancelled;
  }

  /// REQ-MISC-035: ONE provider request of the agent chat, made by the core
  /// ([request] is the JSON of `barechat_agent_http_start`: method, url,
  /// headers, body, headers_timeout_ms, idle_timeout_ms,
  /// no_subscription_on_403). Runs as a core job polled with the UI isolate
  /// free in between; the answer is the core's `{ok, status, body, error_kind,
  /// error_detail}`. When [abort] completes first the core drops the request
  /// and the answer has `error_kind: "aborted"`. The key sits only in
  /// request.headers, in memory.
  Future<Map<String, dynamic>> agentHttp(Map<String, dynamic> request,
      {Future<void>? abort}) async {
    _check();
    final op = _jobSlotId('agent_http');
    final r = _toUtf8(jsonEncode(request));
    final o = _toUtf8(op);
    try {
      final start = _agentHttpStart(_handle, r, o);
      if (start != 0) throw _coreError(_lastFfiError('AgentHttp'));
    } finally {
      malloc.free(r);
      malloc.free(o);
    }
    var done = false;
    abort?.then((_) {
      if (done) return;
      final c = _toUtf8(op);
      try {
        _agentHttpCancel(_handle, c);
      } finally {
        malloc.free(c);
      }
    });
    final po = _toUtf8(op);
    try {
      // The core bounds the call itself (headers wait, idle wait); no cap here.
      while (true) {
        final ptr = _jobPoll(_handle, po);
        final data = decodeCoreJson(_fromUtf8(ptr), what: 'AgentHttp')
            as Map<String, dynamic>;
        if (data.isNotEmpty) return data;
        await Future.delayed(const Duration(milliseconds: 50));
      }
    } finally {
      done = true;
      malloc.free(po);
    }
  }

  /// A threaded read receipt: the user has read the thread rooted at
  /// [threadRootId] up to [eventId]. The core sends it to the server inside
  /// the call, so it runs off the UI isolate. A failure throws.
  @override
  Future<void> markThreadRead(
      String roomId, String threadRootId, String eventId) async {
    _check();
    final r = await _i32OffUi(
        'barechat_mark_thread_read', [roomId, threadRootId, eventId],
        lane: '$roomId read');
    if (r[0] != '0') throw _coreError(_isolateError('MarkThreadRead', r[1]));
  }

  /// Read receipts of [eventId] within one thread ([threadId] is `main` or a
  /// thread root event id), from the local store. Data only.
  @override
  Future<List<BCThreadReceipt>> getThreadReceipts(
      String roomId, String threadId, String eventId) async {
    _check();
    final address = _liveAddress;
    final json = await _guardedOffIsolate(() => _stringArgsIsolate(
        'barechat_get_thread_receipts', address, [roomId, threadId, eventId]));
    final data = decodeCoreJson(json);
    if (data is! List) return const [];
    return data
        .map((r) => BCThreadReceipt.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  /// A space's hierarchy from the server (joined and unjoined children), one
  /// page; off the UI isolate. [from] is the previous page's `next_batch`.
  @override
  Future<BCHierarchyPage> getSpaceHierarchy(String spaceId, {String? from}) async {
    _check();
    final address = _liveAddress;
    final json = await _guardedOffIsolate(() => _stringArgsIsolate(
        'barechat_get_space_hierarchy', address, [spaceId, from ?? '']));
    final data = decodeCoreJson(json);
    return BCHierarchyPage.fromJson(data is Map<String, dynamic> ? data : const {});
  }

  // REQ-CHAT-060: a user's last-known presence (local store, no network
  // round trip). Returns null when nothing has ever been observed.
  @override
  Future<Map<String, dynamic>?> getPresence(String userId) async {
    _check();
    final address = _liveAddress;
    final json = await _guardedOffIsolate(() =>
        _stringArgsIsolate('barechat_get_presence', address, [userId]));
    final data = jsonDecode(json) as Map<String, dynamic>;
    if (data.isEmpty || (data['presence']?.toString() ?? '').isEmpty) return null;
    return data;
  }
  // REQ-E2EE-009: the homeserver may require User-Interactive Auth (a
  // password) to delete a device — barechat_delete_device (lib.rs) sets the
  // same UIA_REQUIRED sentinel bootstrapCrossSigning does when that happens,
  // instead of the generic "Delete device failed" this used to throw
  // unconditionally (which made the call simply fail outright on any
  // homeserver enforcing UIA here, with no way to retry).
  @override Future<void> deleteDevice(String deviceId) async {
    _check();
    final address = _liveAddress;
    final r = await _guardedOffIsolate(
        () => _i32ArgsIsolate('barechat_delete_device', address, [deviceId]));
    if (r[0] != '0') {
      final err = _isolateError('Delete device', r[1]);
      if (err.contains('UIA_REQUIRED')) throw const UiaRequiredException();
      throw Exception(err);
    }
  }
  /// purpose: Startup progress from the core (stage, rooms probed so far);
  ///   the none value when the library predates it or the call fails.
  ///   Runs off the UI isolate so a slow core read never parks the UI thread.
  @override
  Future<BCStartupProgress> readStartupProgress() async {
    if (!_available || _handle == nullptr) return BCStartupProgress.none;
    try {
      final address = _liveAddress;
      final json = await PerfTrace.background(
        'startup_progress',
        () => _guardedOffIsolate(() => _startupProgressIsolate(address)),
      );
      if (json.isEmpty) return BCStartupProgress.none;
      return BCStartupProgress.fromJson(
          jsonDecode(json) as Map<String, dynamic>);
    } catch (_) {
      return BCStartupProgress.none;
    }
  }
  /// purpose: The core's sync state (phase, last success, failures, session
  ///   end); the none value when the library predates it or the call fails.
  ///   Runs off the UI isolate so a slow core read never parks the UI thread.
  @override
  Future<BCSyncState> readSyncState() async {
    if (!_available || _handle == nullptr) return BCSyncState.none;
    try {
      final address = _liveAddress;
      final json = await PerfTrace.background(
        'sync_state',
        () => _guardedOffIsolate(() => _syncStateIsolate(address)),
      );
      if (json.isEmpty) return BCSyncState.none;
      return BCSyncState.fromJson(
          jsonDecode(json) as Map<String, dynamic>);
    } catch (_) {
      return BCSyncState.none;
    }
  }
  /// #1846: creates secret storage plus the server-side key backup when the
  /// account has none. Returns the decoded core JSON: `state` is `created`
  /// (then `recovery_key` is present, once), `enabled`, `needs_recovery_key`
  /// (enter the key via [recoverBackup]) or `unknown`; a core failure throws.
  @override
  Future<Map<String, dynamic>> ensureHistoryBackup() async {
    _check();
    final address = _liveAddress;
    final json = await _guardedOffIsolate(() => _stringArgsIsolate(
        'barechat_ensure_history_backup', address, const []));
    if (json.isEmpty) throw Exception('ensure history backup failed');
    final data = decodeCoreJson(json) as Map<String, dynamic>;
    return data;
  }

  /// Resets the key backup after the recovery key was lost: the old server
  /// backup is deleted (history only it held is gone) and a fresh backup plus
  /// recovery key is created. Returns the decoded core JSON: `state` is
  /// `created` (with the NEW `recovery_key`, once) or `error` (with
  /// `error_kind`); an empty core answer throws.
  @override
  Future<Map<String, dynamic>> resetHistoryBackup() async {
    _check();
    final address = _liveAddress;
    final json = await _guardedOffIsolate(() => _stringArgsIsolate(
        'barechat_reset_history_backup', address, const []));
    if (json.isEmpty) throw Exception('reset history backup failed');
    final data = decodeCoreJson(json) as Map<String, dynamic>;
    return data;
  }

  /// Reads the secret storage on the server inside the core: off the UI
  /// isolate like [backupState].
  @override
  Future<Map<String, dynamic>> checkRecoveryKey(String key) async {
    _check();
    final address = _liveAddress;
    final json = await _guardedOffIsolate(() =>
        _stringArgsIsolate('barechat_check_recovery_key', address, [key]));
    if (json.isEmpty) throw Exception('check recovery key failed');
    return decodeCoreJson(json) as Map<String, dynamic>;
  }

  /// Rewrites the secret storage on the server inside the core: off the UI
  /// isolate like [backupState].
  @override
  Future<Map<String, dynamic>> newRecoveryKey() async {
    _check();
    final address = _liveAddress;
    final json = await _guardedOffIsolate(() =>
        _stringArgsIsolate('barechat_new_recovery_key', address, const []));
    if (json.isEmpty) throw Exception('new recovery key failed');
    return decodeCoreJson(json) as Map<String, dynamic>;
  }

  /// The ignore list is read from and written to the server's account data
  /// inside the core: off the UI isolate.
  @override
  Future<void> ignoreUser(String userId) async {
    _check();
    final address = _liveAddress;
    final r = await _guardedOffIsolate(
        () => _i32ArgsIsolate('barechat_ignore_user', address, [userId]));
    if (r[0] != '0') throw Exception('Ignore failed');
  }

  @override
  Future<void> unignoreUser(String userId) async {
    _check();
    final address = _liveAddress;
    final r = await _guardedOffIsolate(
        () => _i32ArgsIsolate('barechat_unignore_user', address, [userId]));
    if (r[0] != '0') throw Exception('Unignore failed');
  }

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
  @override Future<void> syncStart({String? since}) async {
    _check();
    _ensureSyncWakeRegistered();
    final s = since != null ? _toUtf8(since) : nullptr;
    try {
      final r = _syncStart(_handle, s);
      if (r != 0) throw _coreError(_lastFfiError('Sync start'));
    } finally {
      if (s != nullptr) malloc.free(s);
    }
  }
  @override Future<BCSyncResult?> syncPoll() async {
    _check();
    final address = _liveAddress;
    final json = await PerfTrace.background(
      'sync_poll',
      () => _guardedOffIsolate(() => _syncPollIsolate(address)),
    );
    if (json.isEmpty) return null;
    final data = decodeCoreJson(json) as Map<String, dynamic>;
    if (data.isEmpty) return null;
    final rooms = (data['rooms'] as List?)?.map((r) => BCRoom.fromJson(r as Map<String, dynamic>)).toList() ?? [];
    return BCSyncResult(data['next_batch'] as String, rooms: rooms);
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
  /// REQ-ROOM-025: see MatrixBackend.importSession's doc comment.
  /// Deliberately does NOT pass `_handle` — barechat_import_session takes a
  /// bare db_path instead, because it has to run BEFORE any Client/store
  /// exists at that path (see its Rust doc comment).
  @override
  Future<String> importSession(String dbPath, String exportJson, String passphrase,
      {String? storeKey}) async {
    _check();
    // Off the UI isolate: the core first waits for a teardown of this path.
    await storeClosed(dbPath);
    final json = await _importSessionIsolate(
        dbPath, exportJson, passphrase, storeKey ?? '');
    final data = decodeCoreJson(json) as Map<String, dynamic>;
    return data['homeserver']?.toString() ?? '';
  }

  /// [storeKey] is the at-rest key of the store being imported INTO, distinct
  /// from [passphrase], which unwraps the export file; without it the imported
  /// access token would land on disk in plaintext.
  static Future<String> _importSessionIsolate(String dbPath, String exportJson,
          String passphrase, String storeKey) =>
      Isolate.run(() {
        final lib = _tryLoadLibrary();
        if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
        final call =
            lib.lookupFunction<_ImportSessionC, _ImportSessionDart>(
                'barechat_import_session');
        final free = lib.lookupFunction<_FreeStringC, _FreeStringDart>(
            'barechat_free_string');
        final args = [
          for (final a in [dbPath, exportJson, passphrase, storeKey])
            a.toNativeUtf8(allocator: malloc)
        ];
        try {
          final out = call(args[0], args[1], args[2], args[3]);
          if (out == nullptr) return '';
          final s = out.toDartString();
          free(out);
          return s;
        } finally {
          args.forEach(malloc.free);
        }
      });
  @override Future<String?> getProfileField(String key) async {
    _check();
    final address = _liveAddress;
    // [value, error]: the error text is read on the background isolate, right
    // after the call, and only for an empty value.
    final r = await _guardedOffIsolate(() => _getProfileFieldIsolate(address, key));
    if (r[0].isNotEmpty) return r[0];
    final err = _isolateError('getProfileField', r[1]);
    // Empty result only means "field not set" — throw only if Rust
    // recorded a real error (same convention as getOwnDisplayName).
    if (err != 'getProfileField failed') throw Exception(err);
    return null;
  }
  static Future<List<String>> _getProfileFieldIsolate(int address, String key) =>
      Isolate.run(() {
        final value = _stringCallArgsInIsolate(
                address, 'barechat_get_profile_field', [key]) ??
            '';
        if (value.isNotEmpty) return <String>[value, ''];
        final lib = _tryLoadLibrary();
        final error = lib == null
            ? ''
            : _readLastErrorInIsolate(lib, Pointer<Void>.fromAddress(address));
        return <String>['', error];
      });
  /// Account-profile writes: the server is asked inside the core, off the UI
  /// isolate.
  @override
  Future<void> setProfileField(String key, String value) async {
    _check();
    final address = _liveAddress;
    final r = await _guardedOffIsolate(() => _i32ArgsIsolate(
        'barechat_set_profile_field', address, [key, value]));
    if (r[0] != '0') throw _coreError(_isolateError('Set profile field', r[1]));
  }
  @override
  Future<void> deleteProfileField(String key) async {
    _check();
    final address = _liveAddress;
    final r = await _guardedOffIsolate(() =>
        _i32ArgsIsolate('barechat_delete_profile_field', address, [key]));
    if (r[0] != '0') throw _coreError(_isolateError('Delete profile field', r[1]));
  }
  @override
  Future<Map<String, dynamic>> crossSigningStatus() async {
    _check();
    final address = _liveAddress;
    final json = await _guardedOffIsolate(() => _stringArgsIsolate(
        'barechat_cross_signing_status', address, const []));
    return decodeCoreJson(json) as Map<String, dynamic>;
  }
  /// Password reset and third-party-id verification talk to the homeserver (or
  /// an identity server) inside the core: off the UI isolate.
  @override
  Future<void> confirmPasswordReset(
      String homeserver, String sid, String clientSecret, String newPassword) async {
    _check();
    final address = _liveAddress;
    final r = await _guardedOffIsolate(() => _i32ArgsIsolate(
        'barechat_confirm_password_reset',
        address,
        [homeserver, sid, clientSecret, newPassword]));
    if (r[0] != '0') throw _coreError(_isolateError('Confirm password reset', r[1]));
  }
  @override
  Future<void> submitVerificationToken(
      String submitUrl, String sid, String clientSecret, String token) async {
    _check();
    final address = _liveAddress;
    final r = await _guardedOffIsolate(() => _i32ArgsIsolate(
        'barechat_submit_verification_token',
        address,
        [submitUrl, sid, clientSecret, token]));
    if (r[0] != '0') throw _coreError(_isolateError('Verify code', r[1]));
  }
  /// Local state-store write (no server), run off the UI isolate for the same
  /// reason as the calls above: the core holds the handle's runtime while it runs.
  @override
  Future<void> markStorySeen(String roomId, String eventId) async {
    _check();
    final r = await _i32OffUi(
        'barechat_mark_story_seen', [roomId, eventId],
        lane: '$roomId read');
    if (r[0] != '0') throw _coreError(_isolateError('MarkStorySeen', r[1]));
  }
  @override Future<List<Map<String, String>>> listCustomProfileFields() async {
    _check();
    // Logged out: nothing to ask the server, so no isolate and no network.
    if (!isLoggedIn) return [];
    // Off the UI isolate: the call blocks on the network.
    final addr = _liveAddress;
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
  @override Future<void> bootstrapCrossSigning() async {
    _check();
    // Uploads the cross-signing keys to the server inside block_on: off the UI
    // isolate. The error text is read on that isolate.
    final r = await _i32OffUi('barechat_bootstrap_cross_signing', const []);
    if (r[0] != '0') {
      // Sentinel set by Rust (native/barechat_core/src/lib.rs, UIA_REQUIRED)
      // when the homeserver requires a password for this call — REQ-AUTH-026.
      if (r[1].contains('UIA_REQUIRED')) throw const UiaRequiredException();
      throw _coreError(_isolateError('Bootstrap cross-signing', r[1]));
    }
  }
  @override
  Future<void> bootstrapCrossSigningWithPassword(String password) async {
    _check();
    final r = await _i32OffUi(
        'barechat_bootstrap_cross_signing_with_password', [password]);
    if (r[0] != '0') throw _coreError(_isolateError('Bootstrap cross-signing', r[1]));
  }
  // REQ-ROOM-046: each recovery has its own core slot, so two recoveries are
  // serialized here (the second waits, then runs with its own key).
  final SingleSlotGate _recoverBackupGate = SingleSlotGate();
  @override Future<void> recoverBackup(String recoveryKey) =>
      _recoverBackupGate.run(() => _recoverBackupNow(recoveryKey));
  Future<void> _recoverBackupNow(String recoveryKey) async {
    _check(); final k = _toUtf8(recoveryKey);
    final jobOp = _jobSlotId('recover_backup'); final jo = _toUtf8(jobOp);
    try {
      final start = _recoverBackup(_handle, k, jo);
      if (start != 0) throw _coreError(_lastFfiError('RecoverBackup'));
    } finally { malloc.free(k); malloc.free(jo); }
    await _awaitJob(jobOp, action: 'RecoverBackup');
  }
  @override Future<String?> getRoomNotificationMode(String roomId) async {
    _check();
    // The first call builds the push-rule settings (may reach the server): off
    // the UI isolate.
    final address = _liveAddress;
    final s = await _guardedOffIsolate(() => _stringArgsIsolate(
        'barechat_get_room_notification_mode', address, [roomId]));
    if (s.isEmpty) return null;
    final data = jsonDecode(s) as Map<String, dynamic>;
    return data['mode'] as String?;
  }
  /// The room's still-pending local echoes, read by the core inside block_on:
  /// off the UI isolate. An error answer is the documented empty list.
  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async {
    _check();
    final address = _liveAddress;
    final json = await _guardedOffIsolate(() =>
        _stringArgsIsolate('barechat_get_pending_sends', address, [roomId]));
    final data = jsonDecode(json);
    if (data is List) return data.cast<Map<String, dynamic>>();
    // Not an empty list: the chat keeps what it shows (REQ-CHAT-064).
    throw _coreError(data is Map ? '${data['error']}' : 'GetPendingSends');
  }
  /// A `int f(handle, args...)` core call (0 is success) off the UI isolate,
  /// under the dispose guard. Result `[code, error]`, the error read on the
  /// isolate that made the call (see [_i32ArgsIsolate]).
  Future<List<String>> _i32OffUi(String symbol, List<Object> args,
      {String? lane}) async {
    final address = _liveAddress;
    return _guardedOffIsolate(() => roomWrites.run(
        lane ?? RoomWriteQueue.laneOf(args),
        () => _i32ArgsIsolate(symbol, address, args)));
  }
  @override Future<void> setRoomNotificationMode(String roomId, String mode) async {
    _check(); final m = mode == 'mute' ? 2 : (mode == 'mentions' ? 1 : 0);
    // Writes a push rule on the server: off the UI isolate.
    final r = await _i32OffUi('barechat_set_room_notification_mode', [roomId, m]);
    if (r[0] != '0') throw _coreError(_isolateError('SetRoomNotificationMode', r[1]));
  }
  @override
  Future<void> unmuteRoom(String roomId, bool isEncrypted, bool isOneToOne) async {
    _check();
    final r = await _i32OffUi('barechat_unmute_room',
        [roomId, isEncrypted ? 1 : 0, isOneToOne ? 1 : 0]);
    if (r[0] != '0') throw _coreError(_isolateError('UnmuteRoom', r[1]));
  }
  /// Room tags are account-data writes on the server: off the UI isolate.
  @override
  Future<void> setRoomFavourite(String roomId, bool isFavourite) async {
    _check();
    final r = await _i32OffUi('barechat_set_room_favourite', [roomId, isFavourite ? 1 : 0]);
    if (r[0] != '0') throw _coreError(_isolateError('SetRoomFavourite', r[1]));
  }
  @override
  Future<void> setRoomLowPriority(String roomId, bool isLowPriority) async {
    _check();
    final r = await _i32OffUi('barechat_set_room_low_priority', [roomId, isLowPriority ? 1 : 0]);
    if (r[0] != '0') throw _coreError(_isolateError('SetRoomLowPriority', r[1]));
  }
  /// A power-level change is a state event sent to the server: off the UI
  /// isolate.
  @override
  Future<void> setPowerLevel(String roomId, String userId, int level) async {
    _check();
    final r = await _i32OffUi('barechat_set_user_power_level', [roomId, userId, level]);
    if (r[0] != '0') throw Exception('Set power level failed');
  }
  /// The avatar bytes were uploaded by the job-polled [uploadMediaForRoom] /
  /// [uploadMedia]; these two only write the resulting mxc URL (room state,
  /// profile plus every joined room's member event) and wait on the server.
  @override
  Future<void> setAvatar(String roomId, String mxcUrl) async {
    _check();
    final r = await _i32OffUi('barechat_set_room_avatar', [roomId, mxcUrl]);
    if (r[0] != '0') throw Exception('Set avatar failed');
  }
  @override
  Future<void> setOwnAvatar(String mxcUrl) async {
    _check();
    final r = await _i32OffUi('barechat_set_own_avatar', [mxcUrl]);
    if (r[0] != '0') throw Exception('Set own avatar failed');
  }
  @override
  Future<void> deactivateAccount(String password) async {
    _check();
    final r = await _i32OffUi('barechat_deactivate_account', [password]);
    if (r[0] != '0') throw _coreError(_isolateError('Delete account', r[1]));
  }
  // Device verification. The flow lives in the core, keyed by the handle, so
  // the calls reach it from a short-lived isolate exactly as from the UI one.
  // They run one after another (a status poll never overlaps a confirm), and a
  // status poll that arrives while one is already running shares its answer.
  final SingleSlotGate _verificationGate = SingleSlotGate();
  Future<Map<String, dynamic>>? _verificationStatusInFlight;
  @override
  Future<void> verifyDevice(String userId, String deviceId) async {
    _check();
    final r = await _verificationGate
        .run(() => _i32OffUi('barechat_verify_device', [userId, deviceId]));
    if (r[0] != '0') throw Exception('Verification failed');
  }
  @override
  Future<void> verificationStart(String userId, String deviceId) async {
    _check();
    final r = await _verificationGate
        .run(() => _i32OffUi('barechat_verification_start', [userId, deviceId]));
    if (r[0] != '0') throw _coreError(_isolateError('Start verification', r[1]));
  }
  @override
  Future<void> verificationAccept(String userId, String flowId) async {
    _check();
    final r = await _verificationGate
        .run(() => _i32OffUi('barechat_verification_accept', [userId, flowId]));
    if (r[0] != '0') throw _coreError(_isolateError('Accept verification', r[1]));
  }
  @override
  Future<Map<String, dynamic>> verificationStatus() async {
    _check();
    return _verificationStatusInFlight ??= _verificationGate.run(() async {
      final address = _liveAddress;
      final json = await _guardedOffIsolate(() =>
          _stringArgsIsolate('barechat_verification_status', address, const []));
      return decodeCoreJson(json) as Map<String, dynamic>;
    }).whenComplete(() => _verificationStatusInFlight = null);
  }
  @override
  Future<void> verificationConfirm() async {
    _check();
    final r = await _verificationGate
        .run(() => _i32OffUi('barechat_verification_confirm', const []));
    if (r[0] != '0') throw _coreError(_isolateError('Confirm verification', r[1]));
  }
  @override
  Future<void> verificationMismatch() async {
    _check();
    final r = await _verificationGate
        .run(() => _i32OffUi('barechat_verification_mismatch', const []));
    if (r[0] != '0') throw _coreError(_isolateError('Verification', r[1]));
  }
  @override
  Future<void> verificationCancel() async {
    _check();
    final r = await _verificationGate
        .run(() => _i32OffUi('barechat_verification_cancel', const []));
    if (r[0] != '0') throw _coreError(_isolateError('Cancel verification', r[1]));
  }
  @override Future<List<BCSearchResult>> searchMessages(
    String query, {
    Set<String>? rooms,
  }) async {
    _check();
    if (rooms != null && rooms.isEmpty) return [];
    final address = _liveAddress;
    final only = rooms == null ? null : jsonEncode(rooms.toList());
    final s = await _guardedOffIsolate(
        () => _searchMessagesIsolate(address, query, only));
    if (s == null) return [];
    final data = jsonDecode(s);
    if (data is Map && data['error'] != null) throw Exception(data['error']);
    final list = (data as List?) ?? [];
    return list.map((e) => BCSearchResult.fromJson(e as Map<String, dynamic>)).toList();
  }
  /// The server-side search runs inside the core (limit 20): off the UI
  /// isolate. Static, so the isolate message carries no `this`. Null when the
  /// core returns null.
  static Future<String?> _searchMessagesIsolate(
          int address, String query, String? rooms) =>
      Isolate.run(() => _searchMessagesInIsolate(address, query, rooms));
  static String? _searchMessagesInIsolate(
      int handleAddress, String query, String? rooms) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final freeString =
        lib.lookupFunction<_FreeStringC, _FreeStringDart>('barechat_free_string');
    final handle = Pointer<Void>.fromAddress(handleAddress);
    final q = query.toNativeUtf8(allocator: malloc);
    final r = rooms?.toNativeUtf8(allocator: malloc);
    try {
      final out = r == null
          ? lib.lookupFunction<_SearchMessagesC, _SearchMessagesDart>(
              'barechat_search_messages')(handle, q, 20)
          : lib.lookupFunction<_SearchMessagesInC, _SearchMessagesInDart>(
              'barechat_search_messages_in')(handle, q, r, 20);
      if (out == nullptr) return null;
      final s = out.toDartString();
      freeString(out);
      return s;
    } finally {
      malloc.free(q);
      if (r != null) malloc.free(r);
    }
  }

  // ── Stories (REQ-CHAT-016 / REQ-MISC-018) — see matrix_backend.dart's doc
  // comments on each method for the contract; native/barechat_core/src/
  // lib.rs's "stories" section for the Rust side.
  // REQ-ROOM-046: find-or-create must run once; concurrent callers share it.
  Future<String?>? _ensureStoryRoomInFlight;
  @override Future<String?> ensureStoryRoom() =>
      _ensureStoryRoomInFlight ??=
          _ensureStoryRoomNow().whenComplete(() => _ensureStoryRoomInFlight = null);
  Future<String?> _ensureStoryRoomNow() async {
    _check();
    final jobOp = _jobSlotId('ensure_story_room'); final jo = _toUtf8(jobOp);
    try {
      final start = _ensureStoryRoom(_handle, jo);
      if (start != 0) throw _coreError(_lastFfiError('EnsureStoryRoom'));
    } finally { malloc.free(jo); }
    final data = await _awaitJob(jobOp, action: 'EnsureStoryRoom');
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
    final jobOp = _jobSlotId('post_story'); final jo = _toUtf8(jobOp);
    try {
      final start = _postStory(_handle, r, ptr, data.length, mime, fname, smt, ov, overlayDx, overlayDy, jo);
      if (start != 0) throw _coreError(_lastFfiError('PostStory'));
    } finally {
      malloc.free(r); malloc.free(ptr); malloc.free(mime);
      if (fname != nullptr) malloc.free(fname);
      malloc.free(smt); malloc.free(ov); malloc.free(jo);
    }
    final result = await _awaitJob(jobOp, action: 'PostStory');
    return result['event_id']?.toString();
  }

  @override Future<void> inviteStoryViewer(String userId) async {
    _check();
    final u = _toUtf8(userId);
    final jobOp = _jobSlotId('invite_story_viewer'); final jo = _toUtf8(jobOp);
    try {
      final start = _inviteStoryViewer(_handle, u, jo);
      if (start != 0) throw _coreError(_lastFfiError('InviteStoryViewer'));
    } finally { malloc.free(u); malloc.free(jo); }
    await _awaitJob(jobOp, action: 'InviteStoryViewer');
  }

  @override Future<void> removeStoryViewer(String userId) async {
    _check();
    final u = _toUtf8(userId);
    final jobOp = _jobSlotId('remove_story_viewer'); final jo = _toUtf8(jobOp);
    try {
      final start = _removeStoryViewer(_handle, u, jo);
      if (start != 0) throw _coreError(_lastFfiError('RemoveStoryViewer'));
    } finally { malloc.free(u); malloc.free(jo); }
    await _awaitJob(jobOp, action: 'RemoveStoryViewer');
  }

  @override Future<List<Map<String, dynamic>>> listStoryViewers() async {
    _check();
    final jobOp = _jobSlotId('list_story_viewers'); final jo = _toUtf8(jobOp);
    try {
      final start = _listStoryViewers(_handle, jo);
      if (start != 0) throw _coreError(_lastFfiError('ListStoryViewers'));
    } finally { malloc.free(jo); }
    final data = await _awaitJob(jobOp, action: 'ListStoryViewers');
    final list = (data['viewers'] as List?) ?? const [];
    return list.cast<Map<String, dynamic>>();
  }

  @override Future<List<Map<String, dynamic>>> storyFeed() async {
    _check();
    final jobOp = _jobSlotId('story_feed'); final jo = _toUtf8(jobOp);
    try {
      final start = _storyFeed(_handle, jo);
      if (start != 0) throw _coreError(_lastFfiError('StoryFeed'));
    } finally { malloc.free(jo); }
    final data = await _awaitJob(jobOp, action: 'StoryFeed');
    final list = (data['authors'] as List?) ?? const [];
    return list.cast<Map<String, dynamic>>();
  }

  @override Future<List<Map<String, dynamic>>> getStoryItems(String roomId) async {
    _check();
    final r = _toUtf8(roomId);
    final jobOp = _jobSlotId('get_story_items'); final jo = _toUtf8(jobOp);
    try {
      final start = _getStoryItems(_handle, r, jo);
      if (start != 0) throw _coreError(_lastFfiError('GetStoryItems'));
    } finally { malloc.free(r); malloc.free(jo); }
    final data = await _awaitJob(jobOp, action: 'GetStoryItems');
    final list = (data['items'] as List?) ?? const [];
    return list.cast<Map<String, dynamic>>();
  }



  // Room actions that change something on the server: the core waits for the
  // answer inside the call, so they run off the UI isolate.
  @override
  Future<void> setRoomName(String roomId, String name) async {
    _check();
    await _roomStrCheckedOffUi('barechat_set_room_name', roomId, name,
        failure: 'Set room name failed');
  }

  @override
  Future<void> setRoomTopic(String roomId, String topic) async {
    _check();
    await _roomStrCheckedOffUi('barechat_set_room_topic', roomId, topic,
        failure: 'Set room topic failed');
  }

  @override
  Future<void> pinEvent(String roomId, String eventId) async {
    _check();
    await _roomStrCheckedOffUi('barechat_pin_event', roomId, eventId,
        failure: 'PinEvent failed', coreDetail: true);
  }

  @override
  Future<void> unpinEvent(String roomId, String eventId) async {
    _check();
    await _roomStrCheckedOffUi('barechat_unpin_event', roomId, eventId,
        failure: 'UnpinEvent failed', coreDetail: true);
  }

  @override
  Future<void> inviteUser(String roomId, String userId) async {
    _check();
    await _roomStrCheckedOffUi('barechat_invite_user', roomId, userId,
        failure: 'Invite failed');
  }

  @override
  Future<void> unbanUser(String roomId, String userId) async {
    _check();
    await _roomStrCheckedOffUi('barechat_unban_user', roomId, userId,
        failure: 'Unban failed');
  }

  @override
  Future<void> deleteStory(String roomId, String eventId) async {
    _check();
    await _roomStrCheckedOffUi('barechat_delete_story', roomId, eventId,
        failure: 'DeleteStory failed', coreDetail: true);
  }

  /// [randomBytesBase64] for callers that have no client: the core's generator
  /// needs no handle.
  static String coreRandomBytesBase64(int n) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final ptr = lib.lookupFunction<_RandomBytesBase64C, _RandomBytesBase64Dart>(
      'barechat_random_bytes_base64',
    )(n);
    if (ptr == nullptr) return '';
    final out = ptr.toDartString();
    lib.lookupFunction<_FreeStringC, _FreeStringDart>('barechat_free_string')(
      ptr,
    );
    return out;
  }

  // START_HUB_CORE_CALL
  /// purpose: one `barechat_hub_*` export with its string arguments, on a
  ///   short-lived isolate (the calls block on disk and network); answers the
  ///   JSON envelope. The hub is process-global in the core: no handle.
  /// intent: static, so the isolate carries only the symbol and the strings;
  ///   an argument may hold an invitation and is never logged.
  static Future<String> hubCall(String symbol, List<String> args) =>
      Isolate.run(() => _hubCallInIsolate(symbol, args));

  static String _hubCallInIsolate(String symbol, List<String> args) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final freeString =
        lib.lookupFunction<_FreeStringC, _FreeStringDart>('barechat_free_string');
    final native = [for (final a in args) a.toNativeUtf8(allocator: malloc)];
    try {
      final ptr = switch (native.length) {
        0 => lib.lookupFunction<Pointer<Utf8> Function(),
            Pointer<Utf8> Function()>(symbol)(),
        1 => lib.lookupFunction<Pointer<Utf8> Function(Pointer<Utf8>),
            Pointer<Utf8> Function(Pointer<Utf8>)>(symbol)(native[0]),
        _ => lib.lookupFunction<
            Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>),
            Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>)>(symbol)(
            native[0], native[1]),
      };
      if (ptr == nullptr) return '';
      final answer = ptr.toDartString();
      freeString(ptr);
      return answer;
    } finally {
      native.forEach(malloc.free);
    }
  }
  // END_HUB_CORE_CALL

  // __AUTO_METHODS__

  @override
  Future<String?> sendMessage(String roomId, String jsonContent,
      {String? sendToken}) async {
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
    // REQ-MEDIA-075: with a token the core registers the send under it, so
    // cancelSend(roomId, token) can abort it before the event exists.
    final tok = _toUtf8(sendToken ?? '');
    try {
      final start = (sendToken == null || sendToken.isEmpty)
          ? _sendMessageStart(_handle, r, j, o)
          : _sendMessageTokenStart(_handle, r, j, o, tok);
      if (start != 0) throw _coreError(_lastFfiError('SendMessage'), call: 'send');    } finally { malloc.free(r); malloc.free(j); malloc.free(o); malloc.free(tok); }
    return _awaitSendResult(op);
  }

  @override
  Future<int> holdUnqueuedMedia(Duration wait) async {
    if (_handle == nullptr) return 0;
    final address = _liveAddress;
    // Not on a write lane: a write still waiting there must not delay this.
    final r = await _guardedOffIsolate(() => _i32ArgsIsolate(
        'barechat_hold_unqueued_media', address, [wait.inMilliseconds]));
    final n = int.tryParse(r[0]) ?? 0;
    return n < 0 ? 0 : n;
  }

  @override
  bool holdMedia(
    String roomId,
    List<int> data,
    String mimeType,
    String filename,
    String caption,
  ) {
    if (_handle == nullptr) return false;
    final r = _toUtf8(roomId);
    final mime = _toUtf8(mimeType);
    final name = _toUtf8(filename);
    final cap = _toUtf8(caption);
    final ptr = _mallocBytes(data);
    try {
      return _holdMedia(_handle, r, ptr, data.length, mime, name, cap) == 0;
    } finally {
      malloc.free(r); malloc.free(mime); malloc.free(name); malloc.free(cap);
      malloc.free(ptr);
    }
  }

  @override
  Future<String?> sendMessageOnce(
      String roomId, String jsonContent, String transactionId) async {
    _check();
    final r = _toUtf8(roomId);
    final j = _toUtf8(jsonContent);
    final op = 'send_message:${_sendSeq++}';
    final o = _toUtf8(op);
    final t = _toUtf8(transactionId);
    try {
      final start = _sendMessageTxnStart(_handle, r, j, o, t);
      if (start != 0) throw _coreError(_lastFfiError('SendMessage'), call: 'send');
    } finally { malloc.free(r); malloc.free(j); malloc.free(o); malloc.free(t); }
    return _awaitSendResult(op);
  }

  /// Polls the send job started under [op] (by one of the
  /// `barechat_send_*_start` calls that answer with an event id) until it has
  /// a result, with the isolate free in between. Returns the event id; a send
  /// that is durably queued but not yet confirmed throws
  /// [MessageQueuedException], one cancelled by its token throws
  /// [MessageCancelledException].
  Future<String?> _awaitSendResult(String op) async {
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
          if (data['cancelled'] == true) throw const MessageCancelledException();
          if (data['failed'] == true) {
            throw MessageFailedException(
              data['local_id']?.toString() ?? '',
              data['reason']?.toString() ?? '',
            );
          }
          return data['event_id']?.toString();
        }
        await Future.delayed(const Duration(milliseconds: 20));
      }
    } finally { malloc.free(po); }
    throw Exception('SendMessage timed out');
  }

  /// Sends an event of [eventType] (a spec `m.sticker` has its own event type,
  /// content without msgtype) through the same persisted send queue as
  /// [sendMessage]: the job returns at once, the wait is polled with the UI
  /// isolate free, an offline send is queued (and replayed with this type
  /// after a restart) and reported as [MessageQueuedException]. With a
  /// [sendToken] the core registers the send so [cancelSend] can abort it.
  @override
  Future<String?> sendTypedEvent(String roomId, String eventType,
      String contentJson, {String? sendToken}) async {
    _check();
    final r = _toUtf8(roomId);
    final t = _toUtf8(eventType);
    final j = _toUtf8(contentJson);
    final op = 'send_event:${_sendSeq++}';
    final o = _toUtf8(op);
    final tok = _toUtf8(sendToken ?? '');
    try {
      final start = _sendEventStart(_handle, r, t, j, o, tok);
      if (start != 0) throw _coreError(_lastFfiError('SendEvent'), call: 'send');    } finally { malloc.free(r); malloc.free(t); malloc.free(j); malloc.free(o); malloc.free(tok); }
    return _awaitSendResult(op);
  }

  int _sendSeq = 0;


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
    final mine = _handle;
    final po = _toUtf8(op);
    try {
      for (var i = 0; i < 15000; i++) {
        if (_handle != mine) throw const SessionClosedError();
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
  /// [_stringCallOffUi], the isolate is spawned by a static helper. For the
  /// calls whose result nobody reads (a receipt, a typing notice).
  Future<void> _roomStrCallOffUi(
      String symbol, String first, String second) async {
    // Nobody reads the answer (receipt, typing): in order among themselves,
    // never holding up the room's other writes.
    await _roomStrResultOffUi(symbol, first, second, lane: '$first $symbol');
  }

  /// The same call, with what the core answered: `[code, error]`, where the
  /// error text is the core's last error and is read only when the code is not
  /// zero (on this isolate, right after the call, so nothing can overwrite it).
  Future<List<String>> _roomStrResultOffUi(
      String symbol, String first, String second,
      {String? lane}) async {
    final address = _liveAddress;
    return PerfTrace.background(
      symbol.replaceFirst('barechat_', ''),
      () => _guardedOffIsolate(
        () => roomWrites.run(
          lane ?? RoomWriteQueue.laneOf([first]),
          () => _roomStrCallIsolate(symbol, address, first, second),
        ),
      ),
    );
  }

  /// The core's `barechat_enable_encryption` sends a PUT of
  /// `m.room.encryption` and waits for the homeserver inside the call
  /// (`block_on`). On the UI isolate a slow server froze the whole app until
  /// the HTTP timeout; here it runs on a short-lived isolate under the dispose
  /// guard, and only the caller waits. Same failure text as before.
  @override
  Future<void> enableEncryption(String roomId) async {
    _check();
    final address = _liveAddress;
    final out = await PerfTrace.background(
      'enable_encryption',
      () => _guardedOffIsolate(() => roomWrites.run(
          roomId, () => _enableEncryptionIsolate(address, roomId))),
    );
    if (out[0] != '0') {
      throw Exception(out[1].isEmpty
          ? 'EnableEncryption failed'
          : 'EnableEncryption failed: ${out[1]}');
    }
  }

  /// Static on purpose, for the reason given at [_stringCallIsolate].
  static Future<List<String>> _enableEncryptionIsolate(
          int address, String roomId) =>
      Isolate.run(() => _enableEncryptionInIsolate(address, roomId));

  /// `[code, error]`; the error is the core's last error, read on this
  /// isolate right after the call and only when the code is not zero.
  static List<String> _enableEncryptionInIsolate(
      int handleAddress, String roomId) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final call = lib.lookupFunction<_EnableEncryptionC, _EnableEncryptionDart>(
        'barechat_enable_encryption');
    final handle = Pointer<Void>.fromAddress(handleAddress);
    final room = roomId.toNativeUtf8(allocator: malloc);
    try {
      final rc = call(handle, room);
      var error = '';
      if (rc != 0) {
        try {
          final lastError = lib.lookupFunction<_LastErrorC, _LastErrorDart>(
              'barechat_last_error');
          final freeString = lib.lookupFunction<_FreeStringC, _FreeStringDart>(
              'barechat_free_string');
          final ptr = lastError(handle);
          if (ptr != nullptr) {
            error = ptr.toDartString();
            freeString(ptr);
          }
        } catch (_) {}
      }
      return <String>['$rc', error];
    } finally {
      malloc.free(room);
    }
  }

  /// A room action that changes something on the server (rename, topic, pin,
  /// invite, unban, delete a story). The core makes the request inside the
  /// call and waits for the answer, so on the UI isolate a slow or unreachable
  /// server held the whole app for the 30 s network timeout; here only the
  /// caller waits. A refusal throws exactly as it did before: [failure] is the
  /// message, with the core's own error appended when [coreDetail] is set.
  Future<void> _roomStrCheckedOffUi(
    String symbol,
    String first,
    String second, {
    required String failure,
    bool coreDetail = false,
  }) async {
    final out = await _roomStrResultOffUi(symbol, first, second);
    if (out[0] != '0') {
      throw Exception(coreDetail && out[1].isNotEmpty
          ? '$failure: ${out[1]}'
          : failure);
    }
  }

  static Future<List<String>> _roomStrCallIsolate(
          String symbol, int address, String first, String second) =>
      Isolate.run(() => _roomStrCallInIsolate(symbol, address, first, second));

  static List<String> _roomStrCallInIsolate(
      String symbol, int handleAddress, String first, String second) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final call = lib.lookupFunction<_MarkReadC, _MarkReadDart>(symbol);
    final handle = Pointer<Void>.fromAddress(handleAddress);
    final a = first.toNativeUtf8(allocator: malloc);
    final b = second.toNativeUtf8(allocator: malloc);
    try {
      final rc = call(handle, a, b);
      var error = '';
      if (rc != 0) {
        try {
          // Best effort, like _lastFfiError: a failure here costs the detail
          // of the message, never the refusal itself.
          final lastError = lib.lookupFunction<_LastErrorC, _LastErrorDart>(
              'barechat_last_error');
          final freeString = lib.lookupFunction<_FreeStringC, _FreeStringDart>(
              'barechat_free_string');
          final ptr = lastError(handle);
          if (ptr != nullptr) {
            error = ptr.toDartString();
            freeString(ptr);
          }
        } catch (_) {}
      }
      return <String>['$rc', error];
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
      disambiguatedName: m['disambiguated_name']?.toString(),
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
    final jobOp = _jobSlotId('search_users'); final jo = _toUtf8(jobOp);
    try {
      final start = _searchUserDirectory(_handle, q, limit, jo);
      if (start != 0) throw _coreError(_lastFfiError('SearchUserDirectory'));
    } finally { malloc.free(q); malloc.free(jo); }
    final data = await _awaitJob(jobOp, action: 'SearchUserDirectory');
    final results = (data['results'] as List?) ?? const [];
    return results.map((m) => BCUser(
      (m as Map<String, dynamic>)['user_id'] as String,
      displayName: m['display_name']?.toString(),
      avatarUrl: m['avatar_url']?.toString(),
    )).toList();
  }

  /// purpose: The one place a per-call core job-slot name is built
  ///   (`<base>:<n>`). A slot with a ':' is private to one call: the core drops
  ///   it once its result has been read (see `is_per_call_slot` in the core), so
  ///   two calls never share or replace each other's slot and need no gate.
  /// input: base: String - the operation name, e.g. `messages`.
  /// output: String - a name unused by any earlier call of this backend.
  /// sideEffects: advances the per-backend slot counter.
  String _jobSlotId(String base) => '$base:${_jobSlotSeq++}';
  int _jobSlotSeq = 0;

  // REQ-ROOM-046: every core job (search, create room/space, upload, sticker,
  // stories, account flows, backup recovery) now starts under its own
  // [_jobSlotId] slot, so overlapping calls of one op neither replace each
  // other's slot nor read each other's result. The per-name SingleSlotGates
  // that only worked around the shared fixed names are gone.

  /// REQ-CHAT-076: history reads of different rooms run at the same time. Each
  /// call starts the core job under its own slot name ([_jobSlotId]) and polls
  /// that exact name, so no call waits behind another and each is handed its own
  /// room's page.
  @override
  Future<BCMessagesResult> getMessages(String roomId, {String? from, int limit = 30}) async {
    _check();
    final r = _toUtf8(roomId);
    final f = from != null ? _toUtf8(from) : nullptr;
    final op = _jobSlotId('messages');
    final o = _toUtf8(op);
    try {
      final start = _getMessagesStart(_handle, r, f ?? nullptr, limit, o);
      if (start != 0) throw _coreError(_lastFfiError('GetMessages'));
    } finally { malloc.free(r); if (f != nullptr) malloc.free(f); malloc.free(o); }
    final data = await _awaitJob(op, action: 'GetMessages');
    final events = (data['events'] as List?)?.map((e) => BCEvent.fromJson(e as Map<String, dynamic>)).toList() ?? [];
    return BCMessagesResult(
      events,
      end: data['end']?.toString() ?? '',
      start: data['start']?.toString() ?? '',
      fromCache: data['fromCache'] == true,
    );
  }

  /// REQ-CHAT-075: the newest [limit] events of the room's local event cache,
  /// read with no network call, so an opened room can show its last messages at
  /// once. Own per-call slot, so it never waits behind a history read. Returns
  /// null when nothing is cached: that is "unknown", not "the room is empty".
  @override
  Future<BCMessagesResult?> getCachedMessages(String roomId, {int limit = 30}) async {
    _check();
    final r = _toUtf8(roomId);
    final op = _jobSlotId('cached_messages');
    final o = _toUtf8(op);
    try {
      final start = _getCachedMessages(_handle, r, limit, o);
      if (start != 0) throw _coreError(_lastFfiError('GetCachedMessages'));
    } finally { malloc.free(r); malloc.free(o); }
    final data = await _pollSendJob(op, 'GetCachedMessages');
    return parseCachedMessages(data);
  }

  /// purpose: Turn the core's cache-only history answer into a result.
  /// input: data: `Map<String, dynamic>` - the decoded `cached_messages` job JSON.
  /// output: the cached page (newest first, `fromCache` true), or null when the
  ///   core marked the cache empty or sent no events. Null means "nothing is
  ///   cached", never "the room has no messages".
  /// sideEffects: none.
  @visibleForTesting
  static BCMessagesResult? parseCachedMessages(Map<String, dynamic> data) {
    if (data['cacheEmpty'] == true) return null;
    final events = (data['events'] as List?)
            ?.map((e) => BCEvent.fromJson(e as Map<String, dynamic>))
            .toList() ??
        <BCEvent>[];
    if (events.isEmpty) return null;
    return BCMessagesResult(events, end: '', start: '', fromCache: true);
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
      final result = _redactStart(_liveHandle, r, e, reas, o);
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
      if (result != 0) throw _coreError(_lastFfiError('Redact'));
    } finally { malloc.free(r); malloc.free(e); malloc.free(reas); malloc.free(o); }
    // A job error carries the same text the blocking call recorded for
    // _lastFfiError (the matrix-sdk error, "invalid event id", ...).
    await _pollSendJob(op, 'Redact');
  }

  @override
  Future<String?> createRoom({String? name, String? topic, bool isDm = false, List<String>? inviteUserIds, bool? encrypt}) async {
    _check();
    final n = name != null ? _toUtf8(name) : nullptr;
    final t = topic != null ? _toUtf8(topic) : nullptr;
    final invites = inviteUserIds != null && inviteUserIds.isNotEmpty ? _toUtf8(jsonEncode(inviteUserIds)) : nullptr;
    // REQ-E2EE-005: "encrypt new DMs/rooms by default" setting — read
    // straight from SharedPreferences (see gen_ffi.py's import_paths for why
    // not AppState) through the generated bcReadBool, so an unset pref falls
    // back to the default settings.xml declares for `encryptNewRoomsByDefault`
    // instead of a literal of this file's own, and a user's toggle takes effect
    // on the very next room they create without this file needing to know
    // about AppState's in-memory settings cache at all. An explicit [encrypt]
    // (the New Group dialog's toggle) wins over the stored default.
    final prefs = await SharedPreferences.getInstance();
    final encryptByDefault = encrypt ?? bcReadBool(prefs, SettingKeys.encryptNewRoomsByDefault);
    final jobOp = _jobSlotId('create_room'); final jo = _toUtf8(jobOp);
    try {
      final start = _createRoom(_handle, n ?? nullptr, t ?? nullptr, isDm ? 1 : 0, invites ?? nullptr, encryptByDefault ? 1 : 0, jo);
      if (start != 0) throw _coreError(_lastFfiError('CreateRoom'));
    } finally { if (n != nullptr) malloc.free(n); if (t != nullptr) malloc.free(t); if (invites != nullptr) malloc.free(invites); malloc.free(jo); }
    final data = await _awaitJob(jobOp, action: 'CreateRoom');
    return data['room_id']?.toString();
  }

  @override
  Future<String?> createSpace({String? name, String? topic, List<String>? inviteUserIds}) async {
    _check();
    final n = name != null ? _toUtf8(name) : nullptr;
    final t = topic != null ? _toUtf8(topic) : nullptr;
    final invites = inviteUserIds != null && inviteUserIds.isNotEmpty ? _toUtf8(jsonEncode(inviteUserIds)) : nullptr;
    final jobOp = _jobSlotId('create_space'); final jo = _toUtf8(jobOp);
    try {
      final start = _createSpace(_handle, n ?? nullptr, t ?? nullptr, invites ?? nullptr, jo);
      if (start != 0) throw _coreError(_lastFfiError('CreateSpace'));
    } finally { if (n != nullptr) malloc.free(n); if (t != nullptr) malloc.free(t); if (invites != nullptr) malloc.free(invites); malloc.free(jo); }
    final data = await _awaitJob(jobOp, action: 'CreateSpace');
    return data['room_id']?.toString();
  }

  /// Space-hierarchy calls change or read the server's room state inside the
  /// core: off the UI isolate.
  @override
  Future<void> addSpaceChild(String spaceId, String childRoomId, {bool suggested = false, String? order}) async {
    _check();
    final address = _liveAddress;
    final r = await _guardedOffIsolate(() => roomWrites.run(
        spaceId,
        () => _addSpaceChildIsolate(address, spaceId, childRoomId,
            suggested ? 1 : 0, order != null && order.isNotEmpty ? order : null)));
    if (r[0] != '0') throw _coreError(_isolateError('AddSpaceChild', r[1]));
  }
  /// Result `[code, error]` like [_i32ArgsIsolate]; the optional `order`
  /// goes over as a null pointer when absent.
  static Future<List<String>> _addSpaceChildIsolate(int address, String spaceId,
          String childRoomId, int suggested, String? order) =>
      Isolate.run(() {
        final lib = _tryLoadLibrary();
        if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
        final handle = Pointer<Void>.fromAddress(address);
        final s = spaceId.toNativeUtf8(allocator: malloc);
        final c = childRoomId.toNativeUtf8(allocator: malloc);
        final o = order != null ? order.toNativeUtf8(allocator: malloc) : nullptr;
        try {
          final rc = lib.lookupFunction<_AddSpaceChildC, _AddSpaceChildDart>(
              'barechat_add_space_child')(handle, s, c, suggested, o);
          return <String>[
            '$rc',
            rc != 0 ? _readLastErrorInIsolate(lib, handle) : ''
          ];
        } finally {
          malloc.free(s);
          malloc.free(c);
          if (o != nullptr) malloc.free(o);
        }
      });

  @override
  Future<void> removeSpaceChild(String spaceId, String childRoomId) async {
    _check();
    final r = await _i32OffUi(
        'barechat_remove_space_child', [spaceId, childRoomId]);
    if (r[0] != '0') throw _coreError(_isolateError('RemoveSpaceChild', r[1]));
  }

  @override
  Future<List<BCSpaceChild>> getSpaceChildren(String spaceId) async {
    _check();
    final address = _liveAddress;
    final json = await _guardedOffIsolate(() => _stringArgsIsolate(
        'barechat_get_space_children', address, [spaceId]));
    final data = jsonDecode(json);
    if (data is List) return data.map((c) => BCSpaceChild.fromJson(c as Map<String, dynamic>)).toList();
    return [];
  }

  @override
  Future<String?> uploadMedia(List<int> data, String mimeType, {String? filename}) async {
    _check();
    final mime = _toUtf8(mimeType);
    final fname = filename != null ? _toUtf8(filename) : nullptr;
    final ptr = _mallocBytes(data);
    final jobOp = _jobSlotId('upload'); final jo = _toUtf8(jobOp);
    try {
      final start = _uploadMedia(_handle, ptr, data.length, mime, fname ?? nullptr, jo);
      if (start != 0) throw _coreError(_lastFfiError('UploadMedia'), call: 'media');
    } finally { malloc.free(ptr); malloc.free(mime); if (fname != nullptr) malloc.free(fname); malloc.free(jo); }
    final result = await _awaitJob(jobOp, action: 'UploadMedia');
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
    final jobOp = _jobSlotId('upload'); final jo = _toUtf8(jobOp);
    try {
      final start = _uploadMediaForRoom(_handle, r, ptr, data.length, mime, fname ?? nullptr, jo);
      if (start != 0) throw _coreError(_lastFfiError('UploadMediaForRoom'), call: 'media');
    } finally {
      malloc.free(r); malloc.free(ptr); malloc.free(mime);
      if (fname != nullptr) malloc.free(fname);
      malloc.free(jo);
    }
    return await _awaitJob(jobOp, action: 'UploadMediaForRoom');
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
    bool videoNote = false,
    List<int>? thumbnailBytes,
    String? thumbnailMimeType,
    int? thumbnailWidth,
    int? thumbnailHeight,
    String? sendToken,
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
      // A round video message: the core marks the m.video content with
      // org.barechat.video_note (see media_send.rs).
      if (videoNote) 'video_note': true,
      // Name under which cancelSend can cancel this send while it runs.
      if (sendToken != null && sendToken.isNotEmpty) 'send_token': sendToken,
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
      if (start != 0) throw _coreError(_lastFfiError('SendMedia'), call: 'media');
    } finally {
      malloc.free(r); malloc.free(mime); malloc.free(fname); malloc.free(cap);
      malloc.free(reply); malloc.free(infoJson); malloc.free(ptr);
      malloc.free(thumbMime); malloc.free(o);
      if (hasThumb) malloc.free(thumbPtr);
    }
    final result = await _pollSendJob(op, 'SendMedia');
    if (result['cancelled'] == true) throw const MessageCancelledException();
    if (result['failed'] == true) {
      throw MessageFailedException(
        result['local_id']?.toString() ?? '',
        result['reason']?.toString() ?? '',
      );
    }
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
    final jobOp = _jobSlotId('prepare_sticker'); final jo = _toUtf8(jobOp);
    try {
      final start = _prepareStickerMedia(_handle, r, u, jo);
      if (start != 0) throw _coreError(_lastFfiError('PrepareStickerMedia'));
    } finally { malloc.free(r); malloc.free(u); malloc.free(jo); }
    return await _awaitJob(jobOp, action: 'PrepareStickerMedia');
  }

  @override
  Future<String?> decryptMedia(String jobId, String fileJson) async {
    _check();
    final j = _toUtf8(jobId);
    final f = _toUtf8(fileJson);
    try {
      final start = _decryptMedia(_handle, j, f);
      if (start != 0) throw _coreError(_lastFfiError('DecryptMedia'));
    } finally { malloc.free(j); malloc.free(f); }
    final result = await _awaitJob('decrypt_media:$jobId', action: 'DecryptMedia');
    return result['path']?.toString();
  }

  // REQ-PLAT-026: barechat_media_cache_size/barechat_clear_media_cache
  // return a real value (bytes), not a 0/non-zero status code, so these
  // can't use the generic i32 auto-gen (which throws on non-zero and
  // discards the return value) — hand-written like decryptMedia above.
  /// The homeserver's upload limit (`m.upload.size`) in bytes, clamped to
  /// int32; -1 when unknown (no limit, request failed or timed out). Returns
  /// a value, not a status code, so it is hand-written like mediaCacheSize.
  @override
  Future<int> mediaUploadLimit() async {
    if (!_available) return -1;
    // The core call blocks on a network fetch (up to 10 s), so it runs on a
    // background isolate, with the same dispose guard as the profile reads.
    _busyBackends.add(this);
    _ownProfileReadsInFlight++;
    try {
      final address = _liveAddress;
      return await Isolate.run(() {
        final lib = _tryLoadLibrary();
        if (lib == null) return -1;
        final call = lib.lookupFunction<_MediaUploadLimitC, _MediaUploadLimitDart>(
            'barechat_media_upload_limit');
        return call(Pointer<Void>.fromAddress(address));
      });
    } finally {
      if (--_ownProfileReadsInFlight == 0) _readsDrained();
    }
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
      if (start != 0) throw _coreError(_lastFfiError('SendEdit'), call: 'send');    } finally { malloc.free(r); malloc.free(e); malloc.free(t); malloc.free(mt); malloc.free(mj); malloc.free(ocj); malloc.free(o); }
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
      if (start != 0) throw _coreError(_lastFfiError('SendReply'), call: 'send');    } finally { malloc.free(r); malloc.free(e); malloc.free(t); malloc.free(mj); malloc.free(o); }
    final data = await _pollSendJob(op, 'SendReply');
    return data['event_id']?.toString();
  }



  @override
  Future<void> joinRoom(
    String roomId, {
    List<String> via = const [],
  }) async {
    _check();
    final address = _liveAddress;
    final result =
        await _guardedOffIsolate(() => _joinRoomIsolate(address, roomId, via));
    if (result != 0) throw Exception('Join room failed');
  }

  /// The join waits for the server inside `block_on`; off the UI isolate like
  /// [_getEventIsolate], through static helpers only. [via] goes to the core
  /// as a JSON array and becomes the join request's `server_name` hints.
  static Future<int> _joinRoomIsolate(int address, String roomId, List<String> via) =>
      Isolate.run(() => _joinRoomInIsolate(address, roomId, via));

  static int _joinRoomInIsolate(int handleAddress, String roomId, List<String> via) {
    final lib = _tryLoadLibrary();
    if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
    final call = lib.lookupFunction<_JoinRoomViaC, _JoinRoomViaDart>('barechat_join_room_via');
    final r = roomId.toNativeUtf8(allocator: malloc);
    final v = jsonEncode(via).toNativeUtf8(allocator: malloc);
    try {
      return call(Pointer<Void>.fromAddress(handleAddress), r, v);
    } finally {
      malloc.free(r);
      malloc.free(v);
    }
  }



  /// The directory request waits on the homeserver inside `block_on`; off the
  /// UI isolate like [joinRoom], through static helpers only. The body JSON is
  /// what the core's request builder reads; the answer keeps the endpoint's
  /// page fields, or `error` and `status` when it failed.
  @override
  Future<Map<String, dynamic>> publicRooms({
    String? server,
    String? since,
    String? searchTerm,
    int limit = 50,
  }) async {
    _check();
    final body = <String, dynamic>{'limit': limit};
    if (server != null && server.trim().isNotEmpty) {
      body['server'] = server.trim();
    }
    if (since != null) body['since'] = since;
    if (searchTerm != null && searchTerm.trim().isNotEmpty) {
      body['filter'] = {'generic_search_term': searchTerm.trim()};
    }
    final request = jsonEncode(body);
    final address = _liveAddress;
    final json = await _guardedOffIsolate(
        () => Isolate.run(() => _stringCallArgsInIsolate(
            address, 'barechat_public_rooms', [request])));
    if (json == null || json.isEmpty) {
      throw Exception('Public rooms failed');
    }
    return jsonDecode(json) as Map<String, dynamic>;
  }

  /// The pusher request waits on the homeserver inside `block_on`; off the
  /// UI isolate like [publicRooms], through static helpers only. The core
  /// owns the Matrix request shape (the gateway URL derived from the raw
  /// endpoint, `lang`, `kind`) and refreshes an expired access token on its
  /// own request path; the answer is `{"ok": true}` or `error` and `status`.
  @override
  Future<Map<String, dynamic>> setPusher(Map<String, dynamic> request) async {
    _check();
    final body = jsonEncode(request);
    final address = _liveAddress;
    final json = await _guardedOffIsolate(() => Isolate.run(
        () => _stringCallArgsInIsolate(address, 'barechat_set_pusher', [body])));
    if (json == null || json.isEmpty) {
      throw Exception('Set pusher failed');
    }
    return jsonDecode(json) as Map<String, dynamic>;
  }

  /// The media download waits on the homeserver inside `block_on`; off the UI
  /// isolate like [publicRooms], through static helpers only. The core owns
  /// the authenticated Matrix request, the bearer token and its refresh; the
  /// request names the media (`mxc` or a resolved media `url`) and the `dest`
  /// file, and the answer is `{"path", "content_type", "size"}` or `error`.
  @override
  Future<Map<String, dynamic>> downloadMedia(Map<String, dynamic> request) async {
    _check();
    final body = jsonEncode(request);
    final address = _liveAddress;
    final json = await _guardedOffIsolate(() => Isolate.run(
        () => _stringCallArgsInIsolate(address, 'barechat_download_media', [body])));
    if (json == null || json.isEmpty) {
      throw Exception('Download media failed');
    }
    return jsonDecode(json) as Map<String, dynamic>;
  }

  @override
  Future<void> setDisplayName(
    String name,
  ) async {
    _check();
    final address = _liveAddress;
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
    final addr = _liveAddress;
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
    final address = _liveAddress;
    final json = await _guardedOffIsolate(() => _stringArgsIsolate(
        'barechat_deactivate_account_uia_info', address, const []));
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
    final r = await _i32OffUi(
        'barechat_deactivate_account_with_auth', [jsonEncode(authData)]);
    if (r[0] != '0') throw _coreError(_isolateError('Delete account', r[1]));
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
    await storeClosed(dbPath);
    final rc = await _wipeStoreIsolate(dbPath);
    if (rc != 0 && rc != 1) throw _coreError('Wipe store failed');
  }

  static Future<int> _wipeStoreIsolate(String dbPath) => Isolate.run(() {
        final lib = _tryLoadLibrary();
        if (lib == null) throw UnsupportedError('libbarechat_core.so not available');
        final wipe = lib.lookupFunction<_WipeStoreC, _WipeStoreDart>(
            'barechat_wipe_store');
        final p = dbPath.toNativeUtf8(allocator: malloc);
        try {
          return wipe(p);
        } finally {
          malloc.free(p);
        }
      });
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

/// the client setup (homeserver discovery, store open) that runs
/// before the login request is sent has its own, longer budget: a slow setup
/// is not "the server did not answer".
const authBuildTimeout = Duration(seconds: 90);
const authPollInterval = Duration(milliseconds: 100);

/// Waits for a poll to produce an answer, and refuses to wait forever.
///
/// Throws with [action] named in the message when the answer stays empty past
/// [timeout], so the failure says which step gave up rather than leaving the
/// caller to hang.
///
/// With [buildTimeout] the clock has two phases. Until the core reports
/// `{"phase":"request"}` (the login request is now in flight) the budget is
/// [buildTimeout] and a miss says "timed out: client setup took too long"; from then on
/// [timeout] counts from that moment. A core that never reports a phase keeps
/// the single [timeout] deadline. [now] is a test seam for the clock.
Future<void> pollUntilSettled(
  Future<Map<String, dynamic>> Function() poll,
  String action, {
  Duration timeout = authAnswerTimeout,
  Duration interval = authPollInterval,
  Duration? buildTimeout,
  DateTime Function() now = DateTime.now,
}) async {
  final start = now();
  var deadline = start.add(buildTimeout ?? timeout);
  var inRequest = buildTimeout == null;
  while (true) {
    final data = await poll();
    if (data.containsKey('error')) {
      throw CoreError(
        '$action failed: ${data['error']}',
        kind: CoreErrorKind.fromWire(data['kind']),
      );
    }
    if (data['phase'] == 'request') {
      if (!inRequest) {
        inRequest = true;
        deadline = now().add(timeout);
        debugPrint('${action.toLowerCase()}: client build '
            '${now().difference(start).inMilliseconds}ms');
      }
    } else if (data.isNotEmpty) {
      return;
    }
    if (now().isAfter(deadline)) {
      if (!inRequest) {
        throw Exception('$action timed out: client setup took too long '
            '(${buildTimeout!.inSeconds}s)');
      }
      throw Exception('$action timed out after '
          '${timeout.inSeconds}s with no answer');
    }
    await Future<void>.delayed(interval);
  }
}
