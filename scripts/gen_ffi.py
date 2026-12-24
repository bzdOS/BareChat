#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Generate Dart FFI bindings from a YAML spec.

Reusable across projects — override via CLI args or python imports.
"""

import functools
import re
import yaml, sys, os
from dataclasses import dataclass, field

DEFAULT_LIB_NAME = 'barechat_core'

@dataclass
class GenConfig:
    project: str = 'barechat'                 # dart package name
    lib_name: str = DEFAULT_LIB_NAME           # .so/.dylib name
    prefix: str = 'barechat_'                  # C fn prefix (stripped for dart names)
    class_name: str = 'RustSdkBackend'
    implements: str | None = 'MatrixBackend, LocalMembersSource, CachedMessagesSource, PublicRoomsSource, PusherSource, SessionEndedSource, StartupProgressSource, SyncStateSource, ChatListLatestEventSink, HistoryBackupCapable, EventNotifyActionsSource, TypedEventSender, SyncWakeSource, SendsOnce, KeepsUnsentMedia'
    import_paths: list = field(default_factory=lambda: [
        'package:barechat/barechat/domain/chat_list_event_sink.dart',
        'package:barechat/barechat/domain/core_error_kind.dart',
        'package:barechat/barechat/domain/core_log_source.dart',
        'package:barechat/barechat/domain/history_backup_capable.dart',
        'package:barechat/barechat/domain/keeps_media.dart',
        'package:barechat/barechat/domain/sends_once.dart',
        'package:barechat/barechat/domain/store_key.dart',
        'package:barechat/barechat/domain/latest_wins_sender.dart',
        'package:barechat/barechat/backend/single_slot_gate.dart',
        'package:barechat/barechat/domain/matrix_backend.dart',
        'package:barechat/barechat/domain/models.dart',
        'package:barechat/barechat/domain/notification_decision.dart',
        'package:barechat/barechat/domain/startup_progress.dart',
        'package:barechat/barechat/domain/sync_core_state.dart',
        # Freeze diagnosis: every synchronous call of the core on the UI
        # isolate is timed through PerfTrace.wN (see _constructor).
        'package:barechat/barechat/perf_trace.dart',
        'package:barechat/barechat/backend/room_write_queue.dart',
        # REQ-E2EE-005: createRoom's override reads the "encrypt new rooms by
        # default" setting directly from SharedPreferences (not AppState —
        # app_state.dart imports barechat_backend.dart, which imports this
        # generated file, so importing AppState here would be circular).
        'package:shared_preferences/shared_preferences.dart',
        # REQ-E2EE-005: that override falls back through bcReadBool to the
        # generated default of the setting, not to a literal of its own.
        'package:barechat/barechat/generated/settings.g.dart',
    ])
    # Model types used by the generated backend interface
    model_room: str = 'BCRoom'
    model_user: str = 'BCUser'
    model_event: str = 'BCEvent'
    model_sync_result: str = 'BCSyncResult'
    model_messages_result: str = 'BCMessagesResult'
    init_with_db: bool = True  # init() takes optional dbPath


def to_pascal(s: str, prefix: str) -> str:
    return ''.join(w.capitalize() for w in s.removeprefix(prefix).split('_'))


def _interface_method_names(interface_file: str) -> set:
    """Parse MatrixBackend (or any interface) method names for auto-exclusion.

    Scans for a balanced `Future<...>`/`Stream<...>` span (bracket-depth
    tracking) rather than a `[^>]*` regex class, which stops at the first
    literal `>` — silently failing to match any return type with a nested
    generic, e.g. `Future<Map<String, dynamic>?> verificationStatus(...)`.
    A method whose return type isn't recognized here is NOT auto-excluded,
    so it both gets a hand-written override *and* a broken/duplicate
    auto-generated method — harmless dead code for a `string`/`i32` return,
    but a real compile error for a `bytes`-param method (auto-gen has no
    marshaling for the `bytes` FFI type at all — see uploadMediaForRoom).
    """
    try:
        src = open(interface_file).read()
        names = set()
        for kind in ('Future', 'Stream'):
            idx = 0
            while True:
                start = src.find(f'{kind}<', idx)
                if start == -1:
                    break
                depth = 0
                i = start + len(kind)
                while i < len(src):
                    if src[i] == '<':
                        depth += 1
                    elif src[i] == '>':
                        depth -= 1
                        if depth == 0:
                            i += 1
                            break
                    i += 1
                m = re.match(r'\s+(\w+)\s*\(', src[i:])
                if m:
                    names.add(m.group(1))
                idx = i
        return names
    except OSError:
        return set()


def _auto_exclude(cfg: GenConfig) -> set:
    """FFI names excluded from auto-generation:
    1. methods already declared on the MatrixBackend interface (manually overridden)
    2. internal plumbing (init/free_string/last_error/non-blocking sync)
    """
    iface = _interface_method_names(
        'lib/barechat/domain/matrix_backend.dart'
    ) if cfg.project == 'barechat' else set()
    p = cfg.prefix
    internal = {
        f'{p}init', f'{p}free_string', f'{p}last_error',
        f'{p}destroy',  # dispose() and init own the handle: a method would free it under a call in flight
        f'{p}sync_start', f'{p}sync_poll', f'{p}job_poll',
        f'{p}auth_poll', f'{p}send_message_start',  # called only by sendMessage's override
        f'{p}send_reaction_start', f'{p}send_edit_start', f'{p}send_reply_start',  # likewise
        f'{p}send_media_start', f'{p}send_state_event_start', f'{p}redact_start',  # likewise
        f'{p}hold_unqueued_media', f'{p}hold_media',  # a blocking wait and bytes; the overrides
        f'{p}agent_http_start', f'{p}agent_http_cancel',  # REQ-MISC-035: called only by the agentHttp override
        f'{p}get_room_start', f'{p}get_members_start', f'{p}get_state_event_start',  # called only by the room-read overrides
        f'{p}get_ignored_users_start',  # likewise
        f'{p}get_messages_start', f'{p}get_cached_messages',  # REQ-CHAT-075/076: called only by getMessages / getCachedMessages overrides
        f'{p}error_kind',  # pure; called only by the template's _coreError
        f'{p}sync_register_wake', f'{p}job_register_wake',  # wake ports; registered by the helpers
        f'{p}random_bytes_base64',  # no handle, u32 argument; hand-written in the helpers
        f'{p}startup_progress',  # JSON map; wrapped in the overrides template
        f'{p}sync_state',  # JSON map; wrapped in the overrides template
        f'{p}ensure_history_backup',  # #1846: returns the core JSON map; wrapped in the overrides template
        f'{p}reset_history_backup',  # same JSON shape; wrapped in the overrides template
        # The seven room actions that wait on the server: hand-written overrides
        # in the template that run the call off the UI isolate.
        f'{p}set_room_name', f'{p}set_room_topic', f'{p}pin_event', f'{p}unpin_event',
        f'{p}invite_user', f'{p}unban_user', f'{p}delete_story',
        # Account calls that wait on the server: hand-written overrides in the
        # template that run the call off the UI isolate.
        f'{p}backup_state', f'{p}enable_backup',
        f'{p}check_recovery_key', f'{p}new_recovery_key', f'{p}ignore_user', f'{p}unignore_user',
        f'{p}delete_device_with_password', f'{p}rename_device',
        # More account/space/profile calls that wait on the server: overrides on
        # the template that run the call off the UI isolate.
        f'{p}set_profile_field', f'{p}delete_profile_field',
        f'{p}cross_signing_status', f'{p}confirm_password_reset',
        f'{p}submit_verification_token', f'{p}remove_space_child',
        f'{p}mark_story_seen',
        # Room-open / chat-list reads that wait inside block_on: overrides on
        # the template that run the call off the UI isolate.
        f'{p}get_pending_sends',
        # Store files: each waits for a closing client, so their overrides run
        # them on a background isolate.
        f'{p}wipe_store', f'{p}import_session', f'{p}wait_teardown',
        # The join with server-name hints: called only by joinRoom's override.
        f'{p}join_room_via',
        # Writes that wait on the server (room tags, mute, power level, avatars,
        # cross-signing, verification, account deactivation): overrides on the
        # template that run the call off the UI isolate.
        # Room writes and the logout's server half: same rule.
        f'{p}logout_remote', f'{p}refresh_access_token',
        f'{p}clear_message_cache', f'{p}discard_room_key',
        f'{p}set_is_direct', f'{p}set_room_archived',
        f'{p}send_poll_response', f'{p}send_call_event',
        f'{p}send_beacon_update', f'{p}start_location_beacon',
        f'{p}stop_location_beacon',
        f'{p}set_room_notification_mode',
        f'{p}unmute_room',
        f'{p}set_room_favourite',
        f'{p}set_room_low_priority',
        f'{p}set_user_power_level',
        f'{p}set_room_avatar',
        f'{p}set_own_avatar',
        f'{p}bootstrap_cross_signing',
        f'{p}bootstrap_cross_signing_with_password',
        f'{p}verify_device',
        f'{p}verification_start',
        f'{p}verification_accept',
        f'{p}verification_status',
        f'{p}verification_confirm',
        f'{p}verification_mismatch',
        f'{p}verification_cancel',
        f'{p}deactivate_account',
        f'{p}deactivate_account_uia_info',
        f'{p}deactivate_account_with_auth',
        f'{p}event_notify_actions',  # hand-written override in the template (off the UI isolate)
        f'{p}mark_thread_read',  # hand-written override in the template (off the UI isolate)
        f'{p}get_thread_relations', f'{p}get_thread_receipts',  # hand-written overrides in the template (off the UI isolate)
        f'{p}enable_encryption',  # hand-written override in the template (off the UI isolate)
        f'{p}abort_pending_send',  # hand-written override in the template (off the UI isolate)
        f'{p}retry_pending_send',  # hand-written override in the template (off the UI isolate)
        f'{p}cancel_send',  # hand-written override in the template (off the UI isolate)
        f'{p}get_space_hierarchy',
        f'{p}chat_list_compute',  # handle-free: a hand-written static in the template (RustSdkBackend.chatListCompute)
        f'{p}knock',  # only knockRoom (an override on the template) uses it; the generated wrapper had no caller
    }
    # snake_case → camelCase for interface lookup
    out = set(internal)
    # A spec entry with `result:` is generated here even though the interface
    # declares the method: the interface name would otherwise mean "hand-written".
    generated = _result_names()
    return out | {f for f in _all_spec_names()
                  if to_camel(f, p) in iface and f not in generated}


@functools.lru_cache(maxsize=None)
def _spec_functions() -> tuple:
    with open('ffi_spec.yaml') as f:
        return tuple(yaml.safe_load(f)['functions'])


def _result_names() -> set:
    return {fn['name'] for fn in _spec_functions() if fn.get('result')}


def _all_spec_names() -> list:
    return [fn['name'] for fn in _spec_functions()]


def to_camel(s: str, prefix: str) -> str:
    pascal = to_pascal(s, prefix)
    return pascal[0].lower() + pascal[1:]


def gen(spec_path: str, out_path: str, cfg: GenConfig | None = None,
        kinds_out: str | None = None):
    if cfg is None:
        cfg = GenConfig()

    with open(spec_path) as f:
        spec = yaml.safe_load(f)

    funcs = spec['functions']
    gen_funcs = funcs

    lines = []
    _header(lines, cfg)
    _typedefs(lines, gen_funcs, cfg)
    _class_header(lines, cfg)
    _fields(lines, gen_funcs, cfg)
    _constructor(lines, gen_funcs, cfg)
    _helpers(lines, cfg)
    postamble = ''
    if cfg.implements:
        postamble = _interface_methods(lines, funcs, cfg)
    _dispose(lines, cfg)
    lines.append('}')
    if postamble:
        # Hand-written code that belongs to the library but not to the class.
        # It lives in the template after the end marker so that regenerating
        # reproduces the committed file byte for byte; anything left only in
        # the generated file is drift, and the next codegen silently deletes it.
        lines.extend(postamble.strip('\n').split('\n'))

    out = '\n'.join(lines) + '\n'
    with open(out_path, 'w') as f:
        f.write(out)
    print(f'Generated {out_path} ({len(lines)} lines)')
    if kinds_out is not None:
        with open(kinds_out, 'w') as f:
            f.write(gen_error_kinds(spec.get('error_kinds') or []))
        print(f'Generated {kinds_out}')


def _to_lower_camel(s: str) -> str:
    head, *rest = s.split('_')
    return head + ''.join(p.capitalize() for p in rest)


def gen_error_kinds(kinds: list) -> str:
    """The Dart enum for the `error_kinds:` section of ffi_spec.yaml.

    The core sets `"kind": "<name>"` on the error JSON where it classifies the
    failure (native/barechat_core/src/lib.rs, `auth_error_kind`); the wire name
    is the spec name, the Dart name is its lowerCamelCase. [fromWire] maps an
    absent or unknown wire value to null so the caller can fall back."""
    names = [k['name'] for k in kinds]
    if len(set(names)) != len(names):
        raise ValueError(f'duplicate error_kinds names: {names}')
    out = [
        '// Auto-generated by scripts/gen_ffi.py from ffi_spec.yaml error_kinds — DO NOT EDIT',
        '',
        '/// How the core classified a failure (the `"kind"` field of its error JSON).',
        'enum CoreErrorKind {',
    ]
    for i, k in enumerate(kinds):
        out.append(f"  /// {k['doc']}")
        out.append(f"  {_to_lower_camel(k['name'])}('{k['name']}')" + (',' if i < len(kinds) - 1 else ';'))
    out += [
        '',
        '  const CoreErrorKind(this.wire);',
        '',
        '  /// The name the core sends.',
        '  final String wire;',
        '',
        '  /// Null for an absent or unrecognised wire value.',
        '  static CoreErrorKind? fromWire(Object? wire) {',
        '    for (final k in values) {',
        '      if (k.wire == wire) return k;',
        '    }',
        '    return null;',
        '  }',
        '}',
        '',
    ]
    return '\n'.join(out)


def _header(lines, cfg):
    lines.append('// Auto-generated by scripts/gen_ffi.py — DO NOT EDIT')
    lines.append("import 'dart:async';")
    lines.append("import 'dart:ffi';")
    lines.append("import 'dart:io';")
    lines.append("import 'dart:isolate';")
    lines.append("import 'dart:convert';")
    lines.append("import 'package:ffi/ffi.dart';")
    # debugPrint and not print: the load-failure report below is diagnostics, and
    # `print` in a Flutter app is both lint-flagged and dropped in release.
    lines.append("import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;")
    for imp in cfg.import_paths:
        lines.append(f"import '{imp}';")
    # CoreError lives in the domain (UI code must not import the backend);
    # callers of decodeCoreJson that import this file keep seeing it.
    lines.append("export 'package:barechat/barechat/domain/matrix_backend.dart' show CoreError;")
    lines.append('')
    _core_json_helper(lines)


def _core_json_helper(lines):
    """The ONE place a core answer is decoded and an error answer becomes an exception.

    The core answers a failed call with {"error": "..."} where the success
    answer is a list or an object (a null native handle among them, since
    271f). A caller that cast the decoded value to List/Map either got the
    error object back as data or died on a cast error, far from the cause.
    """
    lines.extend([
        '/// purpose: The single decode point for core JSON: returns the decoded value,',
        '///   or throws [CoreError] (domain/matrix_backend.dart, re-exported above)',
        '///   when the core answered {"error": ...}, carrying the core\'s `kind` when',
        '///   it classified the failure. [what] prefixes the text as "<what> failed: ...".',
        'Object? decodeCoreJson(String json, {String? what}) {',
        '  final data = jsonDecode(json);',
        "  if (data is Map && data.containsKey('error')) {",
        "    throw CoreError.fromPoll(Map<String, dynamic>.from(data), action: what);",
        '  }',
        '  return data;',
        '}',
        '',
    ])


def _typedefs(lines, funcs, cfg):
    for fn in funcs:
        name = fn['name']
        # The isolate helpers spell these signatures out themselves.
        if name.removeprefix(cfg.prefix) in _OFF_ISOLATE_READS: continue
        pascal = to_pascal(name, cfg.prefix)
        params_c = ', '.join(_c_type(p) for p in fn['params'])
        ret_c = _c_ret_type(fn['ret'])
        lines.append(f'typedef _{pascal}C = {ret_c} Function({params_c});')
        lines.append(f'typedef _{pascal}Dart = {_dart_type(fn["ret"])} Function({_dart_params(fn["params"])});')
        lines.append('')


def _class_header(lines, cfg):
    impl = f' implements {cfg.implements}' if cfg.implements else ''
    lines.append("/// purpose: The real backend over the Rust SDK's C ABI: owns the native")
    lines.append('/// handle, drives sync jobs, and reports the session end to the router.')
    lines.append(f'class {cfg.class_name}{impl} {{')
    lines.append('  DynamicLibrary? _lib;')
    lines.append('  // Set only by withLookup: native symbols come from it before the library.')
    lines.append('  Function? Function(String symbol)? _fakeLookup;')
    lines.append('  Pointer<Void> _handle = nullptr;')
    lines.append('')


def _isolate_only(fn, cfg):
    """Functions whose hand-written override (ffi_overrides.tpl.dart) looks the
    symbol up itself inside a background isolate, so a class field and an
    init-time lookup for them would be written but never read."""
    return fn['name'] in (f'{cfg.prefix}get_own_display_name',
                          f'{cfg.prefix}get_own_avatar_url',
                          f'{cfg.prefix}change_password',
                          f'{cfg.prefix}list_custom_profile_fields')


def _lookup_only(fn, cfg):
    """Functions whose override resolves the symbol itself where it is used
    (on a background isolate) but which must still be resolved once at init,
    so a core missing the symbol fails there rather than at first use. No
    class field is emitted for them. Also every `job: true` call (REQ-ROOM-045):
    its generated body calls `<name>_start`; the blocking symbol is kept for
    other callers of the core and only checked here."""
    if fn.get('job'):
        return True
    # A blocking wait, run on a background isolate.
    if fn['name'] == f'{cfg.prefix}hold_unqueued_media':
        return True
    return fn['name'] in (f'{cfg.prefix}media_upload_limit',
                          f'{cfg.prefix}wipe_store',
                          f'{cfg.prefix}import_session',
                          f'{cfg.prefix}wait_teardown',
                          f'{cfg.prefix}uia_fallback_url',
                          # Public room directory: resolved on the isolate that
                          # makes the request (the override), like get_rooms.
                          f'{cfg.prefix}public_rooms',
                          # Pusher registration: same shape and the same wait.
                          f'{cfg.prefix}set_pusher',
                          # Media download: resolved on the isolate that makes
                          # the request (the override), like public rooms.
                          f'{cfg.prefix}download_media',
                          # Handle-free; the static chatListCompute resolves the
                          # symbol itself.
                          f'{cfg.prefix}chat_list_compute',
                          f'{cfg.prefix}get_receipts',
                          f'{cfg.prefix}get_room_image_pack',
                          f'{cfg.prefix}get_user_image_pack',
                          # Read through _stringCallOffUi, which resolves the
                          # symbol on its own isolate: on the UI isolate it
                          # held the app for tens of seconds.
                          f'{cfg.prefix}get_rooms',
                          # Sends a receipt to the server inside the core: with
                          # the server slow or unreachable it held the UI
                          # isolate for the whole 30 s network timeout. Called
                          # through _roomStrCallOffUi.
                          f'{cfg.prefix}mark_read',
                          # Same shape and the same wait: the typing notice goes
                          # to the server inside the call. Called through
                          # _roomStrCallOffUi.
                          f'{cfg.prefix}set_typing',
                          # Each of these waits on the server inside block_on;
                          # the overrides call them through a static helper on
                          # a background isolate (_xIsolate), so a UI-isolate
                          # field would only invite calling it there again.
                          f'{cfg.prefix}get_event',
                          f'{cfg.prefix}logout_remote',
                          f'{cfg.prefix}refresh_access_token',
                          f'{cfg.prefix}clear_message_cache',
                          f'{cfg.prefix}discard_room_key',
                          f'{cfg.prefix}set_is_direct',
                          f'{cfg.prefix}set_room_archived',
                          f'{cfg.prefix}send_poll_response',
                          f'{cfg.prefix}send_call_event',
                          f'{cfg.prefix}send_beacon_update',
                          f'{cfg.prefix}start_location_beacon',
                          f'{cfg.prefix}stop_location_beacon',
                          # Evaluates the push rules and may fetch the event:
                          # called through _stringArgsIsolate.
                          f'{cfg.prefix}event_notify_actions',
                          f'{cfg.prefix}join_room',
                          f'{cfg.prefix}join_room_via',
                          f'{cfg.prefix}knock',
                          f'{cfg.prefix}report_content',
                          f'{cfg.prefix}set_display_name',
                          # Room actions that change something on the server
                          # (the core waits for the answer inside the call):
                          # called through _roomStrCheckedOffUi, never on the
                          # UI isolate.
                          f'{cfg.prefix}set_room_name',
                          f'{cfg.prefix}set_room_topic',
                          f'{cfg.prefix}pin_event',
                          f'{cfg.prefix}unpin_event',
                          f'{cfg.prefix}invite_user',
                          f'{cfg.prefix}unban_user',
                          f'{cfg.prefix}delete_story',
                          # enableEncryption: PUT m.room.encryption, off the UI isolate.
                          f'{cfg.prefix}enable_encryption',
                          # abortPendingSend: waits on the send queue lock, off the UI isolate.
                          f'{cfg.prefix}abort_pending_send',
                          f'{cfg.prefix}retry_pending_send',
                          f'{cfg.prefix}cancel_send',
                          # Account calls that wait on the server (devices, key
                          # backup): called through _stringArgsIsolate /
                          # _i32ArgsIsolate on a background isolate.
                          f'{cfg.prefix}get_devices',
                          f'{cfg.prefix}delete_device',
                          f'{cfg.prefix}delete_device_with_password',
                          f'{cfg.prefix}rename_device',
                          f'{cfg.prefix}backup_state',
                          f'{cfg.prefix}enable_backup',
                          f'{cfg.prefix}ensure_history_backup',
                          f'{cfg.prefix}reset_history_backup',
                          f'{cfg.prefix}check_recovery_key',
                          f'{cfg.prefix}new_recovery_key',
                          f'{cfg.prefix}ignore_user',
                          f'{cfg.prefix}unignore_user',
                          # Profile fields, SSO / password-reset / verification
                          # token, space hierarchy, message search, story
                          # seen-marker and cross-signing status: same helpers.
                          f'{cfg.prefix}set_profile_field',
                          f'{cfg.prefix}get_profile_field',
                          f'{cfg.prefix}delete_profile_field',
                          f'{cfg.prefix}get_sso_url',
                          f'{cfg.prefix}confirm_password_reset',
                          f'{cfg.prefix}submit_verification_token',
                          f'{cfg.prefix}add_space_child',
                          f'{cfg.prefix}remove_space_child',
                          f'{cfg.prefix}get_space_children',
                          f'{cfg.prefix}search_messages',
                          f'{cfg.prefix}mark_story_seen',
                          f'{cfg.prefix}cross_signing_status',
                          # Threads and the space hierarchy: server round trips
                          # (and a local receipt read) called through
                          # _stringArgsIsolate.
                          f'{cfg.prefix}mark_thread_read',
                          f'{cfg.prefix}get_thread_relations',
                          f'{cfg.prefix}get_thread_receipts',
                          f'{cfg.prefix}get_space_hierarchy',
                          # Room-open and chat-list reads, same helper.
                          f'{cfg.prefix}get_read_up_to',
                          f'{cfg.prefix}get_presence',
                          f'{cfg.prefix}get_room_notification_mode',
                          f'{cfg.prefix}get_pending_sends',
                          # Writes that wait on the server, same helpers.
                          f'{cfg.prefix}set_room_notification_mode',
                          f'{cfg.prefix}unmute_room',
                          f'{cfg.prefix}set_room_favourite',
                          f'{cfg.prefix}set_room_low_priority',
                          f'{cfg.prefix}set_user_power_level',
                          f'{cfg.prefix}set_room_avatar',
                          f'{cfg.prefix}set_own_avatar',
                          f'{cfg.prefix}bootstrap_cross_signing',
                          f'{cfg.prefix}bootstrap_cross_signing_with_password',
                          f'{cfg.prefix}verify_device',
                          f'{cfg.prefix}verification_start',
                          f'{cfg.prefix}verification_accept',
                          f'{cfg.prefix}verification_status',
                          f'{cfg.prefix}verification_confirm',
                          f'{cfg.prefix}verification_mismatch',
                          f'{cfg.prefix}verification_cancel',
                          f'{cfg.prefix}deactivate_account',
                          f'{cfg.prefix}deactivate_account_uia_info',
                          f'{cfg.prefix}deactivate_account_with_auth')


# Bound only when the library (or a fake) provides them: the field is nullable.
_OPTIONAL_BINDINGS = ('sync_register_wake', 'job_register_wake')

# Read by a static helper on a background isolate that looks the symbol up
# itself; only a comment marks the place among the fields and the bindings.
_OFF_ISOLATE_READS = ('sync_poll', 'startup_progress', 'sync_state')

_WAKE_FIELDS = r'''
  NativeCallable<Void Function(Int32)>? _syncWakeCallable;
  void Function()? _onSyncWake;
  final Map<String, NativeCallable<Void Function(Int32)>> _jobWakeCallables = {};
  final Map<String, Completer<void>> _jobWakeCompleters = {};'''


def _fields(lines, funcs, cfg):
    for fn in funcs:
        short = fn['name'].removeprefix(cfg.prefix)
        if short == 'sync_poll':
            lines.append('  // _syncPoll moved off-isolate: see _syncPollIsolate.')
            continue
        if short == 'startup_progress':
            lines.append('  // _startupProgress and _syncState moved off-isolate: see _startupProgressIsolate / _syncStateIsolate.')
        if short in _OFF_ISOLATE_READS: continue
        if short in _OPTIONAL_BINDINGS:
            pascal = to_pascal(fn['name'], cfg.prefix)
            lines.append(f'  late final _{pascal}Dart? _{to_camel(fn["name"], cfg.prefix)};')
            if short == _OPTIONAL_BINDINGS[-1]:
                lines.extend(_WAKE_FIELDS.split('\n'))
            continue
        if _isolate_only(fn, cfg) or _lookup_only(fn, cfg): continue
        lines.append(f'  late final _{to_pascal(fn["name"], cfg.prefix)}Dart _{to_camel(fn["name"], cfg.prefix)};')
    lines.append('')


# PerfTrace has wrappers for 0..13 parameters; a wider function stays untimed.
_MAX_TRACED_ARITY = 13


_FAKE_LOOKUP_CTOR = r'''  /// purpose: A backend whose native calls come from [lookup] (Dart closures
  ///   keyed by symbol name) instead of the loaded library. A symbol [lookup]
  ///   returns null for is absent from the fake: an optional (nullable) binding
  ///   becomes null and is never resolved from the real library, so a fake
  ///   handle cannot meet a real wake function at finalization. Required
  ///   bindings the fake omits still fall back to the loaded library for the
  ///   behaviour tests that bind them but never invoke them. The handle is a
  ///   non-null fake.
  @visibleForTesting
  RustSdkBackend.withLookup(Function? Function(String symbol) lookup, {int handleAddress = 1}) : _available = true {
    _fakeLookup = lookup;
    _lib = _tryLoadLibrary();
    _handle = Pointer<Void>.fromAddress(handleAddress);
    _bindNatives();
  }

  F _native<F extends Function?>(String symbol, F Function() real) {
    final f = _fakeLookup?.call(symbol);
    if (f != null) return f as F;
    // Under a fake backend an optional (nullable) symbol the fake does not
    // provide is absent: leave it null instead of resolving the real library,
    // where a real wake function would later be called with a fake handle and
    // segfault at tester finalization. Required non-nullable bindings keep the
    // real-library fallback the behaviour fakes rely on for symbols they bind
    // but never invoke.
    if (_fakeLookup != null && null is F) return null as F;
    return real();
  }
'''


def _constructor(lines, funcs, cfg):
    lines.append('  final bool _available;')
    lines.append('  bool get isAvailable => _available;')
    lines.append(f'')
    lines.append(f'  {cfg.class_name}() : _available = _tryLoadLibrary() != null {{')
    lines.append('    if (!_available) return;')
    lines.append('    final lib = _tryLoadLibrary()!;')
    lines.append('    _lib = lib;')
    lines.append('    _bindNatives();')
    lines.append('  }')
    lines.append('')
    lines.extend(_FAKE_LOOKUP_CTOR.split('\n'))
    lines.append('  void _bindNatives() {')
    for fn in funcs:
        if _isolate_only(fn, cfg): continue
        name = fn['name']
        pascal = to_pascal(name, cfg.prefix)
        short = name.removeprefix(cfg.prefix)
        if short == 'sync_poll':
            lines.append('    // _syncPoll resolved off-isolate in _syncPollIsolate.')
            continue
        if short == 'startup_progress':
            lines.append('    // _startupProgress and _syncState resolved off-isolate in their isolate helpers.')
        if short in _OFF_ISOLATE_READS: continue
        if short in _OPTIONAL_BINDINGS:
            field = f'_{to_camel(name, cfg.prefix)}'
            lines.append('    try {')
            lines.append(f"      {field} = _native<_{pascal}Dart?>('{name}', () => _lib!.lookupFunction<_{pascal}C, _{pascal}Dart>('{name}'));")
            lines.append(f'    }} catch (_) {{ {field} = null; }}')
            continue
        if _lookup_only(fn, cfg):
            lines.append('    // Resolved here only so a core missing this symbol fails at init; the')
            lines.append('    // call site looks it up again on the background isolate that uses it.')
            lines.append(f"    _lib!.lookupFunction<_{pascal}C, _{pascal}Dart>('{name}');")
            continue
        lookup = f"_native<_{pascal}Dart>('{name}', () => _lib!.lookupFunction<_{pascal}C, _{pascal}Dart>('{name}'))"
        arity = len(fn['params'])
        if arity <= _MAX_TRACED_ARITY:
            # Timed on the UI isolate: the wrapper is a pass-through that
            # records when the call began, so a watchdog isolate can name a
            # call that never returns (see lib/barechat/perf_trace.dart).
            short = name.removeprefix(cfg.prefix)
            lookup = f"PerfTrace.w{arity}('{short}', {lookup})"
        lines.append(f"    _{to_camel(name, cfg.prefix)} = {lookup};")
    lines.append('  }')
    lines.append('')


_WAKE_HELPERS = r'''  /// Random bytes from the core CSPRNG (REQ-E2EE-014, thin shell). Used
  /// for store keys and session ids.
  String randomBytesBase64(int n) {
    _check();
    final ptr = _randomBytesBase64(n);
    if (ptr == nullptr) return '';
    return _fromUtf8(ptr);
  }

  @override
  void setSyncWakeListener(void Function()? onWake) {
    _onSyncWake = onWake;
    _ensureSyncWakeRegistered();
  }

  @override
  bool get syncWakeSupported => _syncRegisterWake != null;

  void _ensureSyncWakeRegistered() {
    final reg = _syncRegisterWake;
    if (reg == null || _destroyed) return;
    if (_syncWakeCallable == null) {
      _syncWakeCallable = NativeCallable<Void Function(Int32)>.listener((int _) {
        final cb = _onSyncWake;
        if (cb != null) cb();
      });
    }
    try {
      reg(_handle, _syncWakeCallable!.nativeFunction.address);
    } catch (_) {}
  }
'''


_AWAIT_JOB = r'''  /// Poll a background Rust job (upload, pagination) until done. UI never blocks.
  /// Waits on a Rust wake callback (NativeCallable.listener) when available;
  /// falls back to 100ms polling. Timeout safety kept (maxIters * 100ms).
  Future<Map<String, dynamic>> _awaitJob(String op, {String action = 'Job', int maxIters = 3000}) async {
    final mine = _handle;
    final reg = _jobRegisterWake;
    NativeCallable<Void Function(Int32)>? callable;
    Completer<void>? completer;
    if (reg != null) {
      completer = Completer<void>();
      _jobWakeCompleters[op] = completer;
      callable = NativeCallable<Void Function(Int32)>.listener((int _) {
        final c = _jobWakeCompleters[op];
        if (c != null && !c.isCompleted) c.complete();
      });
      _jobWakeCallables[op] = callable;
      final p = _toUtf8(op);
      try { reg(_handle, p, callable.nativeFunction.address); } finally { malloc.free(p); }
    }
    try {
      for (var i = 0; i < maxIters; i++) {
        if (_handle != mine) throw const SessionClosedError();
        final p = _toUtf8(op);
        final ptr = _jobPoll(_handle, p);
        malloc.free(p);
        final json = _fromUtf8(ptr);
        final data = decodeCoreJson(json, what: action) as Map<String, dynamic>;
        if (data.isNotEmpty) return data;
        if (completer != null) {
          final c = Completer<void>();
          _jobWakeCompleters[op] = c;
          try {
            await c.future.timeout(const Duration(milliseconds: 500));
          } on TimeoutException {
            // safety fallback: loop re-polls
          }
        } else {
          await Future.delayed(const Duration(milliseconds: 100));
        }
      }
      throw Exception('$action timed out');
    } finally {
      if (reg != null) {
        final p = _toUtf8(op);
        try { reg(_handle, p, 0); } catch (_) {} finally { malloc.free(p); }
      }
      _jobWakeCompleters.remove(op);
      final old = _jobWakeCallables.remove(op);
      old?.close();
    }
  }
'''


def _helpers(lines, cfg):
    lines.append('  void _check() {')
    lines.append(f"    if (!_available) throw UnsupportedError('lib{cfg.lib_name}.so not available');")
    lines.append('  }')
    lines.append('')
    lines.append("  String _lastFfiError(String action) {")
    lines.append('    // Best-effort enrichment: try to fetch the Rust side\'s own last-error')
    lines.append('    // string for a more specific message. If *that* FFI call itself throws')
    lines.append('    // (e.g. it races a fresh error clearing the buffer), this still returns')
    lines.append('    // a non-empty, honest fallback below rather than leaving the caller with')
    lines.append('    // nothing — so swallowing this one specific failure never hides a')
    lines.append('    // failure from the user, it only trades a detailed message for a plain one.')
    lines.append('    try {')
    lines.append(f'      final ptr = _{to_camel(f"{cfg.prefix}last_error", cfg.prefix)}(_handle);')
    lines.append('      final msg = ptr != nullptr ? _fromUtf8(ptr) : \'\';')
    lines.append('      if (msg.isNotEmpty && msg != \'\') return \'$action failed: $msg\';')
    lines.append('    } catch (_) {}')
    lines.append("    return '$action failed';")
    lines.append('  }')
    lines.append('')
    lines.extend(_WAKE_HELPERS.split('\n'))
    lines.extend(_AWAIT_JOB.split('\n'))
    # Every candidate's failure is RECORDED rather than discarded. This used to
    # emit four bare `catch (_) {}`, which made a build shipped without its
    # native core indistinguishable from a network outage: isAvailable went
    # false and the UI said "offline". That is not a mode this application has.
    # The core is packaged for every platform it ships on, so failing to load it
    # means the installation is broken, and an application that cannot say which
    # of the two happened is asking its user to guess.
    #
    # This logic was once hand-patched into the GENERATED file, which is why it
    # lives here now: the generated file says DO-NOT-EDIT and means it, and the
    # patch was one gen_ffi.py run away from being erased with no trace.
    # check_gen.py is what noticed.
    lines.append('  /// Why every candidate failed, when none of them worked. Empty on success.')
    lines.append('  ///')
    lines.append('  /// This used to be discarded: each attempt sat in `catch (_) {}`, so a build')
    lines.append('  /// shipped without its native core was indistinguishable from a network')
    lines.append('  /// outage — [isAvailable] went false and the UI said "offline". That is not a')
    lines.append('  /// mode this application has any more. The core is packaged for every platform')
    lines.append('  /// it ships on, so failing to load it means the installation is broken, and an')
    lines.append('  /// application that cannot say which of the two has happened is asking its user')
    lines.append('  /// to guess.')
    lines.append('  static final List<String> loadFailures = <String>[];')
    lines.append('')
    lines.append('  static DynamicLibrary? _open(String path) {')
    lines.append('    try {')
    lines.append('      return DynamicLibrary.open(path);')
    lines.append('    } catch (e) {')
    lines.append("      loadFailures.add('$path: $e');")
    lines.append('      return null;')
    lines.append('    }')
    lines.append('  }')
    lines.append('')
    lines.append('  /// Loads the core from a thread other than the window\'s: the first open of')
    lines.append('  /// the library reads and relocates tens of megabytes. Later opens find it.')
    lines.append('  static Future<void> preload() => Isolate.run(() {')
    lines.append('    _tryLoadLibrary();')
    lines.append('  });')
    lines.append('')
    lines.append('  static DynamicLibrary? _tryLoadLibrary() {')
    lines.append('    loadFailures.clear();')
    lines.append('    if (Platform.isLinux) {')
    lines.append('      final candidates = [')
    lines.append("        // Bare name first: resolved through the bundle's own RUNPATH, which is")
    lines.append('        // how an INSTALLED build finds it. The relative paths below only resolve')
    lines.append('        // inside a developer checkout, and for a long time they were the only')
    lines.append('        // ones that ever did.')
    lines.append(f"        'lib{cfg.lib_name}.so',")
    for profile in ('debug', 'release'):
        lines.append(f"        'native/{cfg.lib_name}/target/{profile}/lib{cfg.lib_name}.so',")
        lines.append(f"        'native/{cfg.lib_name}/target/{profile}/deps/lib{cfg.lib_name}.so',")
    lines.append(f"        '/usr/local/lib/lib{cfg.lib_name}.so',")
    lines.append('      ];')
    lines.append('      for (final path in candidates) {')
    lines.append('        final lib = _open(path);')
    lines.append('        if (lib != null) return lib;')
    lines.append('      }')
    lines.append('    } else if (Platform.isAndroid) {')
    lines.append(f"      final lib = _open('lib{cfg.lib_name}.so');")
    lines.append('      if (lib != null) return lib;')
    lines.append("    } else if (Platform.isIOS) { return DynamicLibrary.process(); }")
    lines.append('    else if (Platform.isMacOS) {')
    lines.append('      // The core is linked into the app, not shipped as a dylib: macos/')
    lines.append('      // barechat_core.podspec force_loads the static archive, and no dylib')
    lines.append('      // is in the bundle. Resolve it the iOS way.')
    lines.append('      return DynamicLibrary.process();')
    lines.append('    } else if (Platform.isWindows) {')
    lines.append('      // No "lib" prefix on Windows — matches what `cargo build` names a')
    lines.append(f"      // cdylib there. windows/CMakeLists.txt copies {cfg.lib_name}.dll next to")
    lines.append('      // the runner .exe, so the bare filename resolves via Windows\' default')
    lines.append("      // DLL search order (same directory as the loading executable).")
    lines.append(f"      final lib = _open('{cfg.lib_name}.dll');")
    lines.append('      if (lib != null) return lib;')
    lines.append('    }')
    lines.append('    if (loadFailures.isNotEmpty) {')
    lines.append("      debugPrint('barechat: the native core did not load. '")
    lines.append("          'This is a packaging failure, not an offline state:\\n  '")
    lines.append("          '${loadFailures.join('\\n  ')}');")
    lines.append('    }')
    lines.append('    return null;')
    lines.append('  }')
    lines.append('')
    lines.append('  Pointer<Utf8> _toUtf8(String s) => s.toNativeUtf8(allocator: malloc);')
    lines.append('  String _fromUtf8(Pointer<Utf8> p) {')
    lines.append('    final s = p.toDartString();')
    lines.append(f'    _{to_camel(f"{cfg.prefix}free_string", cfg.prefix)}(p);')
    lines.append('    return s;')
    lines.append('  }')
    lines.append('  Pointer<Uint8> _mallocBytes(List<int> data) {')
    lines.append('    final ptr = malloc.allocate<Uint8>(data.length);')
    lines.append('    for (var i = 0; i < data.length; i++) ptr[i] = data[i];')
    lines.append('    return ptr;')
    lines.append('  }')
    lines.append('')
    lines.append(f'  List<{cfg.model_room}> _parseRooms(String json) {{')
    lines.append('    final data = jsonDecode(json);')
    lines.append(f'    if (data is List) return data.map((r) => {cfg.model_room}.fromJson(r as Map<String, dynamic>)).toList();')
    lines.append('    return [];')
    lines.append('  }')
    lines.append('')


def _interface_methods(lines, funcs, cfg):
    """Splice the hand-written override template, injecting auto-methods at the
    __AUTO_METHODS__ marker. Single source of truth for manual code:
    scripts/ffi_overrides.tpl.dart (edit there, not here)."""
    tpl_path = os.path.join(os.path.dirname(__file__), 'ffi_overrides.tpl.dart')
    with open(tpl_path) as f:
        tpl = f.read()

    # Config placeholder substitution (keep the generator generic).
    tpl = (tpl
        .replace('@MODEL_ROOM@', cfg.model_room)
        .replace('@MODEL_USER@', cfg.model_user)
        .replace('@MODEL_EVENT@', cfg.model_event)
        .replace('@MODEL_SYNC_RESULT@', cfg.model_sync_result)
        .replace('@MODEL_MESSAGES_RESULT@', cfg.model_messages_result))

    # Split at the auto-methods marker.
    marker = '  // __AUTO_METHODS__'
    before, after = tpl.split(marker, 1)
    # Anything after the end marker is the postamble: library-level code that
    # must land AFTER the class closes, returned to the caller rather than
    # emitted here.
    end_marker = '// END_FFI_OVERRIDES_TPL'
    postamble = ''
    if end_marker in after:
        after, postamble = after.split(end_marker, 1)
        # The marker itself still belongs to the class body, where it has
        # always been emitted; only what FOLLOWS it moves past the class
        # close. The newline that separated them goes with the postamble.
        after = after.rstrip('\n') + '\n' + end_marker
    for l in before.split('\n'):
        lines.append(l)
    # Inject generated low-level wrappers (exclusions auto-derived from interface).
    # `<name>_start` of a `job: true` call is called only by that call's generated body.
    job_starts = {f"{f['name']}_start" for f in funcs if f.get('job')}
    excluded = _auto_exclude(cfg) | job_starts
    _auto_methods(lines, [f for f in funcs if f['name'] not in excluded], cfg)
    for l in after.split('\n'):
        lines.append(l)
    return postamble


def _auto_methods(lines, funcs, cfg):
    """Generate auto-wrappers for simple FFI calls (not manually overridden)."""
    p = cfg.prefix
    for fn in funcs:
        name = fn['name']
        if name in (f'{p}last_error', f'{p}sync_start', f'{p}sync_poll', f'{p}job_poll', f'{p}auth_poll'):  # internal / non-blocking
            continue
        ret = fn['ret']
        dart_ret = _dart_ret_type(ret)
        # `method:` names the Dart method when the spec wants a camelCase one
        # (the same key the `result:` path reads); default is the bare name.
        method_name = fn.get('method') or name.removeprefix(p)
        if fn.get('result'):
            _auto_result(lines, fn, cfg)
            continue
        lines.append(f'  Future<{dart_ret}> {method_name}({_method_params(fn, cfg.prefix)}) async {{')
        if ret == 'i32':
            _auto_i32(lines, fn, cfg)
        elif ret == 'string':
            _auto_string(lines, fn, cfg)
        elif ret == 'void':
            if name == f'{p}destroy':
                # REQ-FFI-001, same guard as _dispose() above: destroy() is
                # reachable on its own, and a second call after dispose()
                # would free memory the core has already freed.
                lines.append(f'    if (!_available || _destroyed) return;')
                lines.append(f'    _destroyed = true;')
                lines.append(f'    _{to_camel(name, p)}({_call_args(fn, "")});')
                lines.append(f'    _handle = nullptr;')
            else:
                lines.append(f'    if (!_available) return;')
                lines.append(f'    _{to_camel(name, p)}({_call_args(fn, "")});')
        elif ret == 'pointer':
            lines.append('    _check();')
            lines.append(f"    _handle = _init(dbPath?.toNativeUtf8(allocator: malloc) ?? nullptr);")
        lines.append('  }')
        lines.append('')


def _camel_param(n: str) -> str:
    head, *rest = n.split('_')
    return head + ''.join(w.capitalize() for w in rest)


def _auto_result(lines, fn, cfg):
    """A `ret: string` call whose core answer is a JSON object, returning one key.

    Spec: `result: <key>` -> `Future<String?>` returning `data[<key>]?.toString()`;
    `result: map` -> the whole decoded map (`override: false` omits `@override`, for a method not on MatrixBackend); `result: raw` -> the JSON text,
    error-checked; `result: text` -> the plain string as is (`String?` with
    nullable_ptr, null on a null pointer). `result: status` -> an i32 status, see _auto_status;
    `result: list` -> a list of maps, empty on an error or non-list answer;
    `nullable_ptr: true` (key results only) -> a null pointer
    from the core returns null.
    The answer goes through decodeCoreJson, so {"error": ...} (a null native
    handle among them) throws CoreError. Emitted as an `@override` of the
    interface method; parameters are the spec's, camelCased, in order.
    """
    if fn['result'] == 'status':
        _auto_status(lines, fn, cfg)
        return
    if fn['result'] == 'count':
        _auto_count(lines, fn, cfg)
        return
    p = cfg.prefix
    name = fn['name']
    ps = [q for q in fn['params'] if q['name'] != 'handle']
    sig = ', '.join(('String ' if q['type'] == 'string' else 'int ') + _camel_param(q['name']) for q in ps)
    assert all(q['type'] in ('string', 'i32') for q in ps), name
    mode = fn['result']
    nullable = bool(fn.get('nullable_ptr'))
    assert not (nullable and mode in ('map', 'raw', 'list')), f'{name}: nullable_ptr needs a key result'
    ret_t = {'map': 'Map<String, dynamic>', 'raw': 'String',
             'list': 'List<Map<String, dynamic>>'}.get(mode, 'String?')
    if mode == 'text':
        ret_t = 'String?' if nullable else 'String'
    if fn.get('override', True):
        lines.append('  @override')
    lines.append(f'  Future<{ret_t}> {fn.get("method") or _camel_param(name.removeprefix(p))}({sig}) async {{')
    lines.append('    _check();')
    strs = [_camel_param(q['name']) for q in ps if q['type'] == 'string']
    for v in strs:
        lines.append(f'    final _{v} = _toUtf8({v});')
    args = ''.join(f', _{_camel_param(q["name"])}' if q['type'] == 'string' else f', {_camel_param(q["name"])}' for q in ps)
    ind = '      ' if strs else '    '
    if strs:
        lines.append('    try {')
    lines.append(f'{ind}final ptr = _{to_camel(name, p)}({_call_args(fn, args)});')
    if nullable and mode != 'text':
        lines.append(f'{ind}if (ptr == nullptr) return null;')
    if mode == 'text':
        # The core's plain string, returned as is (no JSON decoding, no error
        # check); nullable_ptr: a null pointer is null.
        lines.append(f'{ind}return ptr != nullptr ? _fromUtf8(ptr) : null;' if nullable
                     else f'{ind}return _fromUtf8(ptr);')
    else:
        lines.append(f'{ind}final json = _fromUtf8(ptr);')
    if mode == 'text':
        pass
    elif mode == 'list':
        # The documented empty value: an {"error": ...} answer (a null native
        # handle among them) or any non-list answer is an empty list.
        lines.append(f'{ind}final data = jsonDecode(json);')
        lines.append(f'{ind}if (data is List) return data.cast<Map<String, dynamic>>();')
        lines.append(f'{ind}return const [];')
    elif mode == 'map':
        lines.append(f'{ind}return decodeCoreJson(json) as Map<String, dynamic>;')
    elif mode == 'raw':
        lines.append(f'{ind}decodeCoreJson(json);')
        lines.append(f'{ind}return json;')
    else:
        lines.append(f'{ind}final data = decodeCoreJson(json) as Map<String, dynamic>;')
        lines.append(f"{ind}return data['{mode}']?.toString();")
    if strs:
        lines.append('    } finally {')
        for v in strs:
            lines.append(f'      malloc.free(_{v});')
        lines.append('    }')
    lines.append('  }')
    lines.append('')


def _auto_count(lines, fn, cfg):
    """An `ret: i32` call that returns a value (a count or size): `result: count`.

    A direct, on-isolate call whose value is returned as `Future<int>`, with no
    error handling (a negative value is the caller's to interpret). When the
    client is unavailable the method returns `unavailable:` (default 0); with
    `guard_handle: true` a null `_handle` does the same. `scale: N` multiplies
    the core's value (KiB -> bytes). `skip_empty: <param>` also returns the
    default for an empty `json` list param. `override: false` omits `@override`
    (a method not on MatrixBackend). Params: `string` (marshalled, freed),
    `json` (jsonEncode'd, `dart:` type), `i32` (`optional: named` with a
    `default:` becomes a named int parameter).
    """
    p = cfg.prefix
    name = fn['name']
    ps = [q for q in fn['params'] if q['name'] != 'handle']
    assert all(q['type'] in ('string', 'i32', 'json') for q in ps), name
    dflt = fn.get('unavailable', 0)
    opt = [q for q in ps if q.get('optional') == 'named']
    assert all(q['type'] == 'i32' and 'default' in q for q in opt) and ps[len(ps) - len(opt):] == opt, name
    pos = [q for q in ps if q not in opt]
    def dt(q):
        return q.get('dart', 'Object?') if q['type'] == 'json' else {'string': 'String', 'i32': 'int'}[q['type']]
    sig = ', '.join(f"{dt(q)} {_camel_param(q['name'])}" for q in pos)
    if opt:
        sig += (', ' if sig else '') + '{' + ', '.join(f"int {_camel_param(q['name'])} = {q['default']}" for q in opt) + '}'
    cond = ['!_available']
    if fn.get('guard_handle'):
        cond.append('_handle == nullptr')
    if fn.get('skip_empty'):
        cond.append(f"{_camel_param(fn['skip_empty'])}.isEmpty")
    marsh = [q for q in ps if q['type'] in ('string', 'json')]
    args = ''.join(f", _{_camel_param(q['name'])}" if q in marsh else f", {_camel_param(q['name'])}" for q in ps)
    call = f"_{to_camel(name, p)}({_call_args(fn, args)})"
    if fn.get('scale'):
        call += f" * {fn['scale']}"
    if fn.get('override', True):
        lines.append('  @override')
    lines.append(f'  Future<int> {fn.get("method") or _camel_param(name.removeprefix(p))}({sig}) async {{')
    lines.append(f"    if ({' || '.join(cond)}) return {dflt};")
    for q in marsh:
        n = _camel_param(q['name'])
        lines.append(f"    final _{n} = _toUtf8({'jsonEncode(' + n + ')' if q['type'] == 'json' else n});")
    if marsh:
        lines.append(f"    try {{ return {call}; }} finally {{ " + ' '.join(f"malloc.free(_{_camel_param(q['name'])});" for q in marsh) + ' }')
    else:
        lines.append(f'    return {call};')
    lines.append('  }')
    lines.append('')


def _auto_status(lines, fn, cfg):
    """An `ret: i32` call that is 0 on success: `result: status`.

    Any nonzero status throws `Exception(<error>)`. `error:` is the exact text;
    with `last_error: true` it is `_lastFfiError('<error>')` (the core's own
    last-error text is appended), otherwise the literal text. Parameters are
    the spec's, camelCased, in order: `string` is marshalled and freed, `i32`
    passes through, `bool` is sent as 0/1, `method:` names the Dart method when
    it differs from the camelCased C name, `sync: true` emits a non-async body
    (a failure throws at the call, not through the Future) ending in
    `return Future.value();`, `optional: named` (string params, see the comment at the use), `json` (Dart type from the param's
    `dart:` key, default Object?) is jsonEncode'd, marshalled and freed.
    `job: true` (REQ-ROOM-045): the call does not block the UI isolate. The body
    starts the core job through the spec's `<name>_start(handle, args..., op)`
    under its own per-call slot (`_jobSlotId`), throws `Exception(<error>)` when
    the start is refused, then `await _awaitJob(op, action: <error text>)`, which
    throws the core's own failure text; `sync` is ignored (the method is async).
    """
    p = cfg.prefix
    name = fn['name']
    ps = [q for q in fn['params'] if q['name'] != 'handle']
    assert all(q['type'] in ('string', 'i32', 'bool', 'json') for q in ps), name
    text = fn['error'].replace("'", "\\'")
    err = f"_lastFfiError('{text}')" if fn.get('last_error') else f"'{text}'"
    # A core error text becomes a CoreError carrying the core's own kind of it
    # (barechat_error_kind); a fixed text of the generator stays an Exception.
    throw = f'throw _coreError({err})' if fn.get('last_error') else f'throw Exception({err})'
    dart = {'string': 'String', 'i32': 'int', 'bool': 'bool'}
    # `optional: named` (string only, after the positionals): `{String? x}`;
    # with `default: 'd'` the core gets `x ?? 'd'`, without it a null x is a
    # null pointer (freed only when set).
    opt = [q for q in ps if q.get('optional') == 'named']
    assert all(q['type'] == 'string' for q in opt) and ps[len(ps) - len(opt):] == opt, name
    pos = [q for q in ps if q not in opt]
    sig = ', '.join(f"{q.get('dart', 'Object?') if q['type'] == 'json' else dart[q['type']]} {_camel_param(q['name'])}" for q in pos)
    if opt:
        sig += (', ' if sig else '') + '{' + ', '.join(f"String? {_camel_param(q['name'])}" for q in opt) + '}'
    marsh = [q for q in ps if q['type'] in ('string', 'json')]
    def nullable(q):
        return q.get('optional') == 'named' and 'default' not in q
    def arg(q):
        n = _camel_param(q['name'])
        if nullable(q):
            return f', _{n} ?? nullptr'
        return {'string': f', _{n}', 'json': f', _{n}', 'bool': f', {n} ? 1 : 0', 'i32': f', {n}'}[q['type']]
    args = ''.join(arg(q) for q in ps)
    is_job = bool(fn.get('job'))
    if is_job:
        _auto_status_job(lines, fn, cfg, sig, marsh, nullable, arg, args, err)
        return
    lines.append('  @override')
    lines.append(f'  Future<void> {fn.get('method') or _camel_param(name.removeprefix(p))}({sig}){'' if fn.get('sync') else ' async'} {{')
    lines.append('    _check();')
    for q in marsh:
        n = _camel_param(q['name'])
        if nullable(q):
            lines.append(f'    final _{n} = {n} != null ? _toUtf8({n}) : nullptr;')
        elif q.get('optional') == 'named':
            dflt = q['default'].replace("'", "\\'")
            lines.append(f"    final _{n} = _toUtf8({n} ?? '{dflt}');")
        else:
            lines.append(f"    final _{n} = _toUtf8({'jsonEncode(' + n + ')' if q['type'] == 'json' else n});")
    ind = '      ' if marsh else '    '
    if marsh:
        lines.append('    try {')
    lines.append(f'{ind}final result = _{to_camel(name, p)}({_call_args(fn, args)});')
    lines.append(f'{ind}if (result != 0) {throw};')
    if marsh:
        lines.append('    } finally {')
        for q in marsh:
            n = _camel_param(q['name'])
            lines.append(f'      if (_{n} != nullptr) malloc.free(_{n});' if nullable(q) else f'      malloc.free(_{n});')
        lines.append('    }')
    if fn.get('sync'):
        lines.append('    return Future.value();')
    lines.append('  }')
    lines.append('')


def _auto_status_job(lines, fn, cfg, sig, marsh, nullable, arg, args, err):
    """START_AUTO_STATUS_JOB
    purpose: Emit the Dart body of a `result: status` call marked `job: true`
      (REQ-ROOM-045): marshal the args, start the core job under a per-call slot,
      free the strings, then await the job so the UI isolate never blocks on the
      homeserver.
    input: lines: output list; fn: the spec entry; cfg; sig: Dart parameter list;
      marsh: marshalled params; nullable/arg: helpers of _auto_status; args: the
      call-argument text; err: Dart expression for the start-refused message.
    output: none; appends Dart source to `lines`.
    sideEffects: mutates `lines`.
    END_AUTO_STATUS_JOB"""
    p = cfg.prefix
    name = fn['name']
    base = name.removeprefix(p)
    text = fn['error'].replace("'", "\\'")
    lines.append('  @override')
    lines.append(f'  Future<void> {fn.get("method") or _camel_param(base)}({sig}) async {{')
    lines.append('    _check();')
    lines.append(f"    final jobOp = _jobSlotId('{base}');")
    for q in marsh:
        n = _camel_param(q['name'])
        if nullable(q):
            lines.append(f'    final _{n} = {n} != null ? _toUtf8({n}) : nullptr;')
        elif q.get('optional') == 'named':
            dflt = q['default'].replace("'", "\\'")
            lines.append(f"    final _{n} = _toUtf8({n} ?? '{dflt}');")
        else:
            lines.append(f"    final _{n} = _toUtf8({'jsonEncode(' + n + ')' if q['type'] == 'json' else n});")
    lines.append('    final _jobOp = _toUtf8(jobOp);')
    lines.append('    try {')
    # A job starts on the UI isolate: a released handle answers as a core failure does.
    start_args = _call_args(fn, args + ", _jobOp").replace('_handle', '_liveHandle', 1)
    lines.append(f'      final started = _{to_camel(name + "_start", p)}({start_args});')
    lines.append(f"      if (started != 0) {'throw _coreError(' + err + ')' if fn.get('last_error') else 'throw Exception(' + err + ')'};")
    lines.append('    } finally {')
    for q in marsh:
        n = _camel_param(q['name'])
        lines.append(f'      if (_{n} != nullptr) malloc.free(_{n});' if nullable(q) else f'      malloc.free(_{n});')
    lines.append('      malloc.free(_jobOp);')
    lines.append('    }')
    lines.append(f"    await _awaitJob(jobOp, action: '{text}');")
    lines.append('  }')
    lines.append('')


def _takes_handle(fn) -> bool:
    """Whether this FFI function actually declares a `handle` parameter.

    Most do, so the emitters used to hardcode `_handle` as the first
    argument. That silently produced a call with one argument too many for a
    function that has no handle at all — and there is a legitimate reason to
    have one: anything that must be callable BEFORE a client exists (e.g.
    barechat_store_state, which reports what kind of store is on disk so the
    caller can decide what to pass to barechat_init). The typedef emitter was
    already spec-driven and got those right, so the mismatch only showed up
    at the call site.
    """
    return any(param['name'] == 'handle' for param in fn['params'])


def _call_args(fn, marshalled) -> str:
    """Argument list for an FFI call, including the leading handle if any.

    `marshalled` is the already-rendered ', arg' string for the non-handle
    parameters, so this only has to decide what comes first and whether a
    separating comma is needed.
    """
    if _takes_handle(fn):
        return f'_handle{marshalled}'
    return marshalled.removeprefix(', ')


def _auto_i32(lines, fn, cfg):
    p = cfg.prefix
    name = fn['name']
    lines.append('    _check();')
    for param in fn['params']:
        if param['name'] == 'handle': continue
        if param['type'] == 'string':
            lines.append(f"    final _{param['name']} = _toUtf8({param['name']});")
    free_vars = [param['name'] for param in fn['params'] if param['name'] != 'handle' and param['type'] == 'string']
    args = ''.join(f', _{param["name"]}' if param['type'] == 'string'
                   else f', {param["name"]}' if param['type'] == 'i32'
                   else f', {param["name"]}'
                   for param in fn['params'] if param['name'] != 'handle' and param['type'] != 'pointer')
    label = f", call: '{fn['call']}'" if fn.get('call') else ''
    lines.append('    try {')
    lines.append(f'      final result = _{to_camel(name, p)}({_call_args(fn, args)});')
    lines.append(f"      if (result != 0) throw _coreError(_lastFfiError('{to_pascal(name, p).replace(p.rstrip('_').capitalize(), '')}'){label});")
    lines.append('    } finally {')
    for v in free_vars:
        lines.append(f'      if (_{v} != nullptr) malloc.free(_{v});')
    lines.append('    }')


def _auto_string(lines, fn, cfg):
    p = cfg.prefix
    name = fn['name']
    lines.append('    _check();')
    for param in fn['params']:
        if param['name'] == 'handle': continue
        if param['type'] == 'string':
            lines.append(f"    final _{param['name']} = {param['name']} != null ? _toUtf8({param['name']}!) : nullptr;")
    free_vars = [param['name'] for param in fn['params'] if param['name'] != 'handle' and param['type'] == 'string']
    if name in (f'{p}get_own_display_name', f'{p}get_own_avatar_url', f'{p}user_id'):
        lines.append(f'    final ptr = _{to_camel(name, p)}({_call_args(fn, "")});')
        lines.append('    return _fromUtf8(ptr);')
    else:
        args = ''.join(f', _{param["name"]}' if param['type'] == 'string'
                       else f', {param["name"]}' if param['type'] == 'i32'
                       else f', {param["name"]}'
                       for param in fn['params'] if param['name'] != 'handle')
        lines.append('    try {')
        lines.append(f'      final ptr = _{to_camel(name, p)}({_call_args(fn, args)});')
        lines.append('      final json = _fromUtf8(ptr);')
        lines.append('      final data = decodeCoreJson(json) as Map<String, dynamic>;')
        lines.append("      return data.toString();")
        lines.append('    } finally {')
        for v in free_vars:
            lines.append(f'      if (_{v} != nullptr) malloc.free(_{v});')
        lines.append('    }')


_DISPOSE_WAKES = r'''    try {
      final reg = _syncRegisterWake;
      if (reg != null) { reg(_handle, 0); }
    } catch (_) {}
    for (final op in _jobWakeCallables.keys.toList()) {
      try { final reg = _jobRegisterWake; if (reg != null) { final p = _toUtf8(op); try { reg(_handle, p, 0); } finally { malloc.free(p); } } } catch (_) {}
    }
    _syncWakeCallable?.close();
    _syncWakeCallable = null;
    for (final c in _jobWakeCallables.values) { c.close(); }
    _jobWakeCallables.clear();
    _jobWakeCompleters.clear();'''


def _dispose(lines, cfg):
    lines.append('  @override')
    lines.append('  void dispose() {')
    # REQ-FFI-001: the double-free guard. `_destroyed` and the nulled handle
    # are the template's (see ffi_overrides.tpl.dart); the generator has to
    # emit the same three lines here, because dispose() is generated rather
    # than hand-written and a guard added only to the template would leave
    # this path destroying a second time.
    lines.append('    if (!_available || _destroyed) return;')
    # A read that is inside the core on a background isolate must not be
    # destroyed underneath it; the read's own completion does the destroy
    # instead (see the template's in-flight counter).
    lines.append('    if (_ownProfileReadsInFlight > 0) {')
    lines.append('      _disposeDeferred = true;')
    lines.append('      return;')
    lines.append('    }')
    lines.append('    _destroyed = true;')
    lines.extend(_DISPOSE_WAKES.split('\n'))
    lines.append(f'    _{to_camel(f"{cfg.prefix}destroy", cfg.prefix)}(_handle);')
    lines.append('    _handle = nullptr;')
    lines.append('  }')


def _wire(t):
    """Native type of a spec param type: `bool` (a Dart bool sent as 0/1) is an
    i32 on the wire and `json` (a Dart value jsonEncode'd) is a string; only
    `result: status` bodies marshal them (see _auto_status)."""
    return {'bool': 'i32', 'json': 'string'}.get(t, t)


def _c_type(p):
    # 'f64' (native Double) exists only for the low-level typedef/field/
    # constructor plumbing below — e.g. postStory's overlay_dx/overlay_dy
    # (a sentinel value stands in for Option<f64>, which can't cross the C
    # ABI). No auto-generated method body ever handles an 'f64' param (see
    # _method_params/_auto_i32/_auto_string, which don't map it) — any
    # function using it must be a hand-written override in
    # ffi_overrides.tpl.dart, same as 'bytes' already requires.
    mapping = {'string': 'Pointer<Utf8>', 'i32': 'Int32', 'pointer': 'Pointer<Void>', 'void': 'Void', 'bytes': 'Pointer<Uint8>', 'f64': 'Double', 'i64': 'Int64', 'u32': 'Uint32'}
    t = mapping[_wire(p['type'])]
    return f'Pointer<{t}>' if p.get('array') else t


def _c_ret_type(ret):
    return {'i32': 'Int32', 'string': 'Pointer<Utf8>', 'void': 'Void', 'pointer': 'Pointer<Void>'}[ret]


def _dart_type(t):
    return {'i32': 'int', 'string': 'Pointer<Utf8>', 'void': 'void', 'pointer': 'Pointer<Void>'}[t]


def _dart_param_type(p):
    mapping = {'string': 'Pointer<Utf8>', 'i32': 'int', 'pointer': 'Pointer<Void>', 'void': 'Void', 'bytes': 'Pointer<Uint8>', 'f64': 'double', 'i64': 'int', 'u32': 'int'}
    t = mapping[_wire(p['type'])]
    return f'Pointer<{t}>' if p.get('array') else t

def _dart_params(params):
    return ', '.join(_dart_param_type(p) for p in params)


def _dart_ret_type(ret):
    return {'i32': 'void', 'string': 'String?', 'void': 'void', 'pointer': 'void'}[ret]


def _method_params(fn, prefix):
    ps = []
    for p in fn['params']:
        if p['name'] == 'handle': continue
        mapping = {'string': f'String {p["name"]}', 'i32': f'int {p["name"]}',
                    'bytes': f'List<int> {p["name"]}', 'pointer': f'Pointer<Void>? {p["name"]}'}
        ps.append(mapping[_wire(p['type'])])
    return ', '.join(ps)


def _to_method(name, prefix):
    return name.removeprefix(prefix)


if __name__ == '__main__':
    spec_path = sys.argv[1] if len(sys.argv) > 1 else 'ffi_spec.yaml'
    out_path = sys.argv[2] if len(sys.argv) > 2 else 'lib/barechat/backend/rust_sdk_backend.dart'
    kinds_out = sys.argv[3] if len(sys.argv) > 3 else 'lib/barechat/domain/core_error_kind.dart'
    gen(spec_path, out_path, kinds_out=kinds_out)
