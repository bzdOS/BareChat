// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Runs every scenario step table that the schema generator writes for the
// headless platform (tool/scenario/generated/*.headless.g.tsv) against the
// REAL app widgets, no display: one testWidgets per scenario file. A step finds
// its widget by the semantics id in the table (find.bySemanticsIdentifier), or
// by the generated ValueKey for that id when the step says by=key. The expected
// text of a step is the English string of its l10n-key (lib/l10n/intl_en.arb,
// the source of AppLocalizations en) or the literal value of the step.
//
// A step whose action this driver does not implement, a step with wired=no, a
// scenario without a fixture, and a step whose widget or text is missing all
// FAIL the test with the step id in the message; nothing is skipped silently.
// All values in the tables are fake; no stand login is used.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show AppExitResponse;
import 'package:barechat/barechat/app/account_records.dart';
import 'package:barechat/barechat/app/app_lock_usecase.dart';
import 'package:barechat/barechat/ui/widgets/app_lock_gate.dart';
import 'package:barechat/utils/platform_infos.dart';
import 'package:barechat/barechat/app/device_records.dart';
import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';

import 'package:barechat/barechat/domain/store_key.dart';
import 'package:barechat/barechat/features/whats_new.dart';
import 'package:barechat/barechat/generated/release_notes.g.dart';
import 'package:barechat/barechat/agent/domain/agent_provider.dart';
import 'package:barechat/barechat/agent/domain/room_access.dart';
import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/hub/hub_agent_tools.dart';
import 'package:barechat/barechat/agent/hub/hub_core.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_view.dart';
import 'package:barechat/barechat/agent/ui/agent_list_entry.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/domain/history_backup_capable.dart';
import 'package:barechat/barechat/ui/account_switch.dart';
import 'package:barechat/barechat/ui/devices_page.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/features/desktop_exit.dart';
import 'package:barechat/barechat/features/linux_file_picker.dart';
import 'package:barechat/barechat/startup_error_app.dart';
import 'package:barechat/barechat/ui/widgets/bc_hover_tip.dart';
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/story_composer.dart';
import 'package:barechat/barechat/ui/widgets/stories_bar.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/room_settings.dart';
import 'package:barechat/barechat/ui/app_settings_page.dart';
import 'package:barechat/barechat/ui/backup_page.dart';
import 'package:barechat/barechat/ui/media_settings.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/barechat/ui/widgets/settings_shell.dart';
import 'package:barechat/barechat/ui/widgets/adaptive_chat_shell.dart';
import 'package:barechat/barechat/agent/mcp/mcp_client.dart';
import 'package:barechat/barechat/ui/widgets/spaces_sidebar.dart';
import 'package:barechat/barechat/agent/mcp/mcp_page.dart';
import 'package:barechat/barechat/agent/ui/agent_settings_page.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/barechat/ui/member_list.dart';
import 'package:barechat/config/routes.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:mocktail/mocktail.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';
import 'agent_fake_core.dart';
import 'support/account_switch_fixtures.dart';
import 'support/finders.g.dart';
import 'support/media_scenario_fixtures.dart';
import 'support/sticker_scenario_fixtures.dart';
import 'package:barechat/barechat/features/sent_file_history.dart';

import '../mocks/fake_hub_core.dart';
import 'support/memory_records.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

const _stepsDir = 'tool/scenario/generated';
const _enArb = 'lib/l10n/intl_en.arb';

/// One row of a step table (a "-" cell is null).
class Step {
  Step(this.cells);
  final Map<String, String?> cells;
  String get id => cells['step']!;
  String get action => cells['action']!;
  String? get sid => cells['semantics-id'];
  String? get assertKind => cells['assert'];
  String? get l10nKey => cells['l10n-key'];
  String? get within => cells['within-semantics-id'];
  String? get value => cells['value'];
  bool get byKey => cells['by'] == 'key';
  bool get wired => cells['wired'] == 'yes';
  String? get param => cells['param'];
  @override
  String toString() => '$id ($action ${sid ?? ''})';
}

List<Step> loadSteps(String text) {
  final lines = const LineSplitter()
      .convert(text)
      .where((l) => l.isNotEmpty && !l.startsWith('#'))
      .toList();
  final head = lines.first.split('\t');
  return [
    for (final l in lines.skip(1))
      Step({
        for (final e in l.split('\t').asMap().entries)
          head[e.key]: e.value == '-' ? null : e.value,
      }),
  ];
}

/// English strings by l10n key, from the ARB file AppLocalizations en is built from.
Map<String, String> loadEnglish() {
  final arb = jsonDecode(File(_enArb).readAsStringSync()) as Map<String, dynamic>;
  return {
    for (final e in arb.entries)
      if (!e.key.startsWith('@') && e.value is String) e.key: e.value as String,
  };
}

/// What a scenario needs around the widgets: its first screen and how long a
/// tap is waited for. Registered by scenario id; an unknown id fails the test.
class Fixture {
  Fixture(this.pump, this.afterTap,
      {this.finish, this.emit, this.calls, this.sync, this.arm, this.restart,
      this.exitApp, this.web});
  /// The web the app sees while the scenario runs (link previews are fetched
  /// by the client itself); null keeps the test binding's default.
  final http.Client Function()? web;
  final Future<void> Function(WidgetTester) pump;
  final Future<void> Function(WidgetTester) afterTap;

  /// Runs after the last step, pass or fail: stops what the fixture started
  /// (flutter_test checks for pending timers before any addTearDown runs).
  final void Function()? finish;

  /// The calls the stub backend recorded, as `send:<body>`,
  /// `react:<event id> <key>` and `redact:<event id>` (the expect-backend-call
  /// step compares against them: a bubble alone also shows for a send the
  /// backend refused); null when the scenario's backend records none.
  final List<String> Function()? calls;

  /// Lets the stub backend's next sync answer (the confirmation of a send, the
  /// reflection of a reaction) reach the app (the wait-sync step).
  final Future<void> Function(WidgetTester)? sync;

  /// Makes the scripted backend deliver one message from the other side with
  /// its next sync answer (the backend-emit step); null when the scenario's
  /// backend cannot, which fails such a step.
  /// A value of the form `<msgtype>|<body>|<mimetype>|<size>[|key=value...]`
  /// with msgtype m.image, m.file, m.video, m.audio or m.sticker is a media
  /// event (see [_ChatBackend.emit]).
  final void Function(String body)? emit;

  /// Sets what the fake pickers hand over next (the arm-picker step):
  /// `files:<name>[,<name>]` for the document picker, `media:<name>[,<name>]`
  /// for the photo and video picker; null when the scenario has no picker.
  final void Function(String spec)? arm;

  /// Starts the app again on what was stored (the restart-app step): the
  /// widget tree and every in-memory object are dropped and rebuilt, the
  /// stored data stays; null when the scenario has no restart.
  final Future<void> Function(WidgetTester)? restart;

  /// Asks the app to exit as the platform does (the exit-app step): the exit
  /// request goes through the binding to the app's exit hook; null when the
  /// scenario has no exit.
  final Future<void> Function(WidgetTester)? exitApp;
}

class _ChatBackend implements MatrixBackend {
  _ChatBackend({this.signedIn = false});

  void Function()? _onWake;

  /// The wake the Rust core would post when it has an answer ready: the app
  /// polls on it instead of on a timer. Only [_WakingChatBackend] exposes it
  /// through [SyncWakeSource]; the plain double must stay a backend without
  /// that optional interface.
  void setSyncWakeListener(void Function()? onWake) => _onWake = onWake;

  bool get syncWakeSupported => true;

  void _wake() {
    final w = _onWake;
    if (w != null) w();
  }

  /// Sync polls served so far, for the wake-optional test.
  int polls = 0;

  /// A saved session: the backend reports a signed-in user and serves its room
  /// in every sync answer, as the app finds it after a restart.
  final bool signedIn;

  /// What the other side sent (a text body, or a media spec, see [_mediaSpec]);
  /// the next [syncPoll] hands them over once.
  final List<String> _incoming = [];
  int _incomingSeq = 0;
  String? _readUpToEventId;
  bool _forceFailSend = false;

  /// Wave 2 (offline/network): while cut, sync answers are held (nothing is
  /// consumed) and own sends end as durably queued, exactly the contract the
  /// real backend gives the app offline (MessageQueuedException with a local
  /// id, listed by getPendingSends). net-restore flushes the queue: every
  /// queued send is confirmed as its own sent event, none is lost or doubled.
  bool _offline = false;
  final List<Map<String, Object?>> _queuedSends = [];
  int _queuedSeq = 0;
  final List<BCEvent> _sentMediaEvents = [];

  void _confirmQueued(Map<String, Object?> q) {
    if (q['kind'] == 'media') {
      final n = ++_mediaSent;
      final ev = BCEvent(
        '\$media$n',
        senderId: '@me:localhost',
        body: q['name'] as String,
        messageType: 'm.file',
        eventType: 'm.room.message',
        originServerTs: _t0 + 600000 + n,
        status: BCEventStatus.sent,
        content: {
          'msgtype': 'm.file',
          'body': q['name'],
          'url': 'mxc://localhost/sent-$n',
          'info': {'mimetype': q['mime'], 'size': q['size']},
        },
      );
      _sentMediaEvents.add(ev);
      _confirmations.add(ev);
    } else {
      sent.add(q['body'] as String);
      _confirmations.add(_ownEvent(sent.length - 1));
    }
  }

  void _flushQueued() {
    for (final q in List.of(_queuedSends)) {
      _confirmQueued(q);
    }
    _queuedSends.clear();
  }
  Map<String, dynamic>? _failedPending;
  Completer<void>? _hangUpload;
  Completer<void>? _hangLogout;
  int _syncBump = 0;

  void emit(String body) {
    if (body.startsWith('control:')) {
      final cmd = body.substring('control:'.length);
      if (cmd.startsWith('read:')) {
        _readUpToEventId = cmd.substring('read:'.length);
      } else if (cmd == 'read-last-sent') {
        _readUpToEventId = sent.isEmpty ? null : '\$sent${sent.length}';
        _incoming.add('__sync__');
      } else if (cmd == 'fail-next-send') {
        _forceFailSend = true;
      } else if (cmd == 'net-cut') {
        _offline = true;
      } else if (cmd == 'net-restore') {
        _offline = false;
        _flushQueued();
        _incoming.add('__sync__');
      } else if (cmd == 'hang-upload') {
        _hangUpload ??= Completer<void>();
      } else if (cmd == 'hang-logout') {
        _hangLogout ??= Completer<void>();
      } else if (cmd == 'unhang-logout') {
        _hangLogout?.complete();
        _hangLogout = null;
      } else if (cmd == 'unhang-upload') {
        _hangUpload?.complete();
        _hangUpload = null;
      } else if (cmd.startsWith('delete-remote:')) {
        final id = cmd.substring('delete-remote:'.length);
        remoteDeleted.add(id);
        _incoming.add('__redact__:$id');
      } else if (cmd == 'delete-remote-last-sent') {
        if (sent.isNotEmpty) {
          remoteDeleted.add('\$sent${sent.length}');
          _incoming.add('__redact__:\$sent${sent.length}');
        }
      } else if (cmd == 'pending-upload') {
        _pendingUploadEventId = '\$pending-upload';
        _reflected.add(BCEvent(
          _pendingUploadEventId!,
          senderId: '@me:localhost',
          body: 'upload.bin',
          messageType: 'm.file',
          eventType: 'm.room.message',
          originServerTs: _t0 + 500000,
          status: BCEventStatus.sending,
        ));
        _incoming.add('__sync__');
      } else if (cmd.startsWith('peer-edit:')) {
        // the other side edits one of its messages: `peer-edit:<id> <text>`
        final rest = cmd.substring('peer-edit:'.length);
        final i = rest.indexOf(' ');
        final text = rest.substring(i + 1);
        final ev = BCEvent(
          '\$peeredit${_edits.length + 1}',
          senderId: '@zara:localhost',
          senderName: 'Zara',
          body: '* $text',
          messageType: 'm.text',
          eventType: 'm.room.message',
          originServerTs: _t0 + 450000,
          status: BCEventStatus.sent,
          content: {
            'msgtype': 'm.text',
            'body': '* $text',
            'm.new_content': {'msgtype': 'm.text', 'body': text},
            'm.relates_to': {
              'rel_type': 'm.replace',
              'event_id': rest.substring(0, i),
            },
          },
        );
        _edits.add(ev);
        _reflected.add(ev);
        _incoming.add('__sync__');
      } else if (cmd == 'clear-pending-upload') {
        _pendingUploadEventId = null;
        _incoming.add('__sync__');
      } else {
        throw StateError('unknown control: $cmd');
      }
      _wake();
      return;
    }
    _incoming.add(body);
    _wake();
  }

  static final _mediaSpec = RegExp(r'^m\.(image|file|video|audio|sticker)\|');

  /// Directory of the files [decryptMedia] hands out; created on first use.
  Directory? _decrypted;

  bool _disposed = false;

  /// Removes what [decryptMedia] wrote and records the teardown once: the exit
  /// guard reads it, and a second dispose (the exit request and the fixture's
  /// own cleanup) must stay a no-op, as the app's own teardown does.
  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    calls.add('dispose');
    final d = _decrypted;
    if (d != null && d.existsSync()) d.deleteSync(recursive: true);
  }

  /// The event of a media spec `<msgtype>|<body>|<mimetype>|<size>` plus
  /// optional `w=`, `h=`, `duration=` (ms), `voice=1`, `poster=1` (a video
  /// thumbnail) and `videoNote=1` pairs. The attachment is an encrypted one
  /// (`content.file`), as in the encrypted room of this fixture; its url names
  /// the kind, which is how [decryptMedia] picks the file it hands back.
  BCEvent _mediaEvent(String spec, int seq) {
    final f = spec.split('|');
    if (f.length < 4) throw StateError('media spec needs 4 fields: $spec');
    final type = f[0];
    final kind = type.substring(2);
    final info = <String, dynamic>{'mimetype': f[2], 'size': int.parse(f[3])};
    final content = <String, dynamic>{'msgtype': type, 'body': f[1]};
    Map<String, dynamic> encrypted(String name) => {
      'url': 'mxc://localhost/$name-$seq',
      'key': {'kty': 'oct', 'alg': 'A256CTR', 'k': 'AAAA', 'ext': true,
              'key_ops': ['encrypt', 'decrypt']},
      'iv': 'AAAAAAAAAAA',
      'hashes': {'sha256': 'AAAA'},
      'v': 'v2',
    };
    for (final kv in f.skip(4)) {
      final i = kv.indexOf('=');
      final k = kv.substring(0, i);
      final v = kv.substring(i + 1);
      switch (k) {
        case 'w' || 'h':
          info[k] = int.parse(v);
        case 'duration':
          info['duration'] = int.parse(v);
        case 'voice':
          content['org.matrix.msc3245.voice'] = <String, dynamic>{};
          content['org.matrix.msc1767.audio'] = {'duration': info['duration']};
        case 'poster':
          info['thumbnail_file'] = encrypted('poster');
          info['thumbnail_info'] = {'mimetype': 'image/jpeg', 'w': 16, 'h': 12};
        case 'videoNote':
          content['org.barechat.video_note'] = true;
        default:
          throw StateError('unknown media spec key $k in $spec');
      }
    }
    content['info'] = info;
    content['file'] = encrypted(kind);
    return BCEvent(
      '\$in$seq',
      senderId: '@yuki:localhost',
      senderName: 'Yuki',
      body: f[1],
      messageType: type,
      eventType: 'm.room.message',
      originServerTs: _t0 + 200000 + seq,
      status: BCEventStatus.sent,
      content: content,
    );
  }

  /// True once every answer the backend had queued (incoming messages, send
  /// confirmations, reflected reactions) was handed to the app's sync poll.
  bool get synced => _offline
      ? (_confirmations.isEmpty && _reflected.isEmpty)
      : (_incoming.isEmpty && _confirmations.isEmpty && _reflected.isEmpty);

  @override
  bool get isLoggedIn => signedIn;

  /// Bodies of the messages the app sent; they come back from [getMessages].
  final List<String> sent = [];

  /// Every call the app made that a step can assert on, in order.
  final List<String> calls = [];

  /// Event ids the app redacted; [getMessages] serves them as removed.
  final Set<String> redacted = {};
  /// Event ids reported as deleted by the other side (shows x-tick-deleted).
  final Set<String> remoteDeleted = {};
  String? _pendingUploadEventId;

  /// Own sent events the next sync answer confirms (the echo of the send).
  final List<BCEvent> _confirmations = [];

  /// Reactions the app sent, as `eventId key`; each is reflected back as the
  /// user's own reaction event with the next sync answer.
  final List<String> reactions = [];
  final List<BCEvent> _reflected = [];

  /// The edits the app sent, as the server holds them: `m.replace` events.
  /// Served by [getMessages] and reflected once with the next sync answer.
  final List<BCEvent> _edits = [];

  @override
  Future<String?> sendEdit(
    String roomId,
    String editEventId,
    String newText, {
    String msgtype = 'm.text',
    String? mentionsJson,
    String? originalContentJson,
  }) async {
    calls.add('edit:$editEventId $newText');
    final id = '\$edit${_edits.length + 1}';
    final ev = BCEvent(
      id,
      senderId: '@me:localhost',
      body: '* $newText',
      messageType: msgtype,
      eventType: 'm.room.message',
      originServerTs: _t0 + 400000 + _edits.length,
      status: BCEventStatus.sent,
      content: {
        'msgtype': msgtype,
        'body': '* $newText',
        'm.new_content': {'msgtype': msgtype, 'body': newText},
        'm.relates_to': {'rel_type': 'm.replace', 'event_id': editEventId},
      },
    );
    _edits.add(ev);
    _reflected.add(ev);
    return id;
  }

  @override
  Future<void> reportContent(String roomId, String eventId, {String? reason}) async {
    calls.add('report:${reason ?? ''}');
  }

  @override
  Future<void> ignoreUser(String userId) async {
    calls.add('ignore:$userId');
  }

  @override
  Future<void> unignoreUser(String userId) async {
    calls.add('unignore:$userId');
  }

  @override
  Future<void> redact(String roomId, String eventId, {String? reason}) async {
    calls.add('redact:$eventId');
    redacted.add(eventId);
    // a revoked reaction is no longer reflected back
    _reflected.removeWhere((e) => e.id == eventId);
  }

  /// The server's answer to a reaction, held until the next sync answer, so
  /// a chip seen before wait-sync is one shown without the server.
  Completer<void>? _reactionAnswer;

  @override
  Future<void> sendReaction(String roomId, String eventId, String reaction) async {
    final answer = _reactionAnswer = Completer<void>();
    calls.add('react:$eventId $reaction');
    reactions.add('$eventId $reaction');
    _reflected.add(
      BCEvent(
        '\$react${reactions.length}',
        senderId: '@me:localhost',
        eventType: 'm.reaction',
        originServerTs: _t0 + 300000 + reactions.length,
        status: BCEventStatus.sent,
        content: {
          'm.relates_to': {
            'rel_type': 'm.annotation',
            'event_id': eventId,
            'key': reaction,
          },
        },
      ),
    );
    await answer.future;
  }

  int _mediaSent = 0;

  /// Records `sendMedia:<name>|<bytes length>|<sha256 of the bytes>` and
  /// `sendMedia-mime:<name>|<mimetype>` (the kind of the attachment follows
  /// from the mimetype: the app passes no msgtype down), and confirms the send.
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
    calls.add('sendMedia:$filename|${data.length}|${sha256Hex(data)}');
    calls.add('sendMedia-mime:$filename|$mimeType');
    calls.add('sendMedia-flags:$filename|voice=$isVoice|videoNote=$videoNote');
    if (_offline) {
      final txn = 'offtxn${++_queuedSeq}';
      _queuedSends.add({'txn': txn, 'kind': 'media', 'name': filename,
                        'mime': mimeType, 'size': data.length});
      throw MessageQueuedException(txn);
    }
    final hang = _hangUpload;
    if (hang != null) await hang.future;
    final n = ++_mediaSent;
    return {
      'event_id': '\$media$n',
      'content': {
        'msgtype': mimeType.startsWith('image/') ? 'm.image' : 'm.file',
        'body': filename,
        'url': 'mxc://localhost/sent-$n',
        'info': {'mimetype': mimeType, 'size': data.length},
      },
    };
  }

  /// The plain uploads (sticker-pack import): `uploadMedia:<name>|<len>|<sha256>|<mime>`;
  /// the answer is `mxc://localhost/upload-<n>`.
  final Set<String> _uploaded = {};
  @override
  Future<String?> uploadMedia(List<int> data, String mimeType, {String? filename}) async {
    calls.add('uploadMedia:$filename|${data.length}|${sha256Hex(data)}|$mimeType');
    final url = 'mxc://localhost/upload-${_uploaded.length + 1}';
    _uploaded.add(url);
    return url;
  }

  /// The content a sticker send takes from the core: the url as it is (the
  /// real core re-uploads a plain sticker as an encrypted attachment in an
  /// encrypted room; this stub does not model that).
  @override
  Future<Map<String, dynamic>?> prepareStickerMedia(String roomId, String mxcUrl) async {
    calls.add('prepareStickerMedia:$mxcUrl');
    return {'url': mxcUrl, 'info': {'mimetype': 'image/png'}};
  }

  @override
  Future<void> archiveSentMedia(List<int> bytes) async {}
  @override
  Future<int> mediaUploadLimit() async => 0;

  @override
  Future<String?> sendMessage(String roomId, String contentJson, {String? sendToken}) async {
    final content = jsonDecode(contentJson) as Map<String, dynamic>;
    final body = content['body'] as String;
    if (_forceFailSend) {
      _forceFailSend = false;
      calls.add('send:$body');
      _failedPending = {
        'transaction_id': 'failtxn1',
        'body': body,
        'wedged': true,
        'can_retry': true,
        'created_at_ms': DateTime.now().millisecondsSinceEpoch,
      };
      throw const MessageFailedException('failtxn1', 'simulated send failure');
    }
    if (_offline) {
      final txn = 'offtxn${++_queuedSeq}';
      calls.add('send:$body');
      _queuedSends.add({'txn': txn, 'kind': 'text', 'body': body});
      throw MessageQueuedException(txn);
    }
    sent.add(body);
    calls.add('send:$body');
    _confirmations.add(_ownEvent(sent.length - 1));
    return '\$sent${sent.length}';
  }

  /// A sticker goes out as the spec event `m.sticker` (own event type, no
  /// msgtype in the content); anything else on this path is a test failure.
  @override
  Future<String?> sendCallEvent(String roomId, String eventType, String contentJson) async {
    final content = jsonDecode(contentJson) as Map<String, dynamic>;
    if (eventType != 'm.sticker') throw StateError('unexpected event type $eventType');
    if (content.containsKey('msgtype')) throw StateError('m.sticker content carries a msgtype');
    final body = content['body'] as String;
    calls.add('send:$body');
    final url = content['url'];
    calls.add('sendSticker:$url|uploaded=${_uploaded.contains(url)}');
    if (_offline) {
      final txn = 'offtxn${++_queuedSeq}';
      _queuedSends.add({'txn': txn, 'kind': 'text', 'body': body});
      throw MessageQueuedException(txn);
    }
    sent.add(body);
    _confirmations.add(_ownEvent(sent.length - 1));
    return '\$sent${sent.length}';
  }

  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<void> setTyping(String roomId, bool typing) async {}
  @override
  Future<BCSyncResult?> syncPoll() async {
    polls++;
    if (_offline) {
      // while cut a sync answer delivers nothing and consumes nothing: held
      // incoming answers and confirmations wait for net-restore
      return BCSyncResult('b${++_incomingSeq}', rooms: const []);
    }
    final bodies = List<String>.of(_incoming.where((b) => b != '__sync__'));
    final hadSync = _incoming.contains('__sync__');
    _incoming.clear();
    final reflected = [..._confirmations, ..._reflected];
    _confirmations.clear();
    _reflected.clear();
    if (!signedIn && bodies.isEmpty && reflected.isEmpty && !hadSync) return BCSyncResult('b', rooms: const []);
    final next = 'b${++_incomingSeq}';
    if (hadSync) _syncBump++;
    if (_reactionAnswer case final answer? when !answer.isCompleted) {
      answer.complete();
    }
    return BCSyncResult(
      next,
      rooms: [
        BCRoom(
          '!r:localhost',
          name: 'Room',
          membership: BCMembership.join,
          memberCount: 3,
          isEncrypted: true,
          latestEventTime: _t0 + 200000,
          notificationCount: _syncBump,
          hasNewMessages: hadSync,
          newEvents: [
            ...reflected,
            for (final b in bodies)
              if (b.startsWith('__redact__:'))
                BCEvent(
                  '\$redact${++_incomingSeq}',
                  senderId: '@yuki:localhost',
                  senderName: 'Yuki',
                  eventType: 'm.room.redaction',
                  originServerTs: DateTime.now().millisecondsSinceEpoch,
                  status: BCEventStatus.sent,
                  content: {'redacts': b.substring('__redact__:'.length)},
                )
              else if (_mediaSpec.hasMatch(b))
                _mediaEvent(b, ++_incomingSeq)
              else
                BCEvent(
                  '\$in${++_incomingSeq}',
                  senderId: '@yuki:localhost',
                  senderName: 'Yuki',
                  body: b,
                  messageType: 'm.text',
                  eventType: 'm.room.message',
                  originServerTs: DateTime.now().millisecondsSinceEpoch,
                  status: BCEventStatus.sent,
                ),
          ],
        ),
      ],
    );
  }
  BCEvent _ownEvent(int i) {
    final id = '\$sent${i + 1}';
    return BCEvent(
      id,
      senderId: '@me:localhost',
      body: sent[i],
      messageType: 'm.text',
      eventType: 'm.room.message',
      originServerTs: _t0 + 100000 + i * 1000,
      redacted: redacted.contains(id),
      status: BCEventStatus.sent,
      content: remoteDeleted.contains(id) ? {'x_remote_deleted': true} : null,
    );
  }

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => roomId != '!r:localhost'
      ? throw Exception('404 M_NOT_FOUND')
      : BCMessagesResult([
    ..._edits.reversed,
    ..._sentMediaEvents.reversed,
    for (var i = 0; i < sent.length; i++) _ownEvent(i),
    for (var i = 0; i < 3; i++)
      BCEvent(
        '\$e$i',
        senderId: '@zara:localhost',
        senderName: 'Zara',
        body: 'body number $i',
        messageType: 'm.text',
        eventType: 'm.room.message',
        originServerTs: _t0 + (3 - i) * 60000,
        status: BCEventStatus.sent,
      ),
  ], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Room', memberCount: 3, isEncrypted: true);
  @override
  Future<List<BCRoom>> getRooms() async => [
    BCRoom('!r:localhost', name: 'Room', memberCount: 3, isEncrypted: true),
  ];
  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;
  @override
  Future<List<String>> getIgnoredUsers() async => const [];
  @override
  Future<String?> getRoomImagePack(String roomId) async => null;
  @override
  Future<String?> getUserImagePack() async => null;
  @override
  Future<List<BCUser>> getMembers(String roomId) async => const [];
  @override
  String? getAccessTokenSync() => null;

  @override
  Future<Map<String, dynamic>> getReadUpTo(String roomId) async =>
      {'read_up_to_event_id': _readUpToEventId};

  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async => [
        for (final q in _queuedSends)
          {
            'transaction_id': q['txn'],
            'body': q['kind'] == 'media' ? q['name'] : q['body'],
            'msgtype': q['kind'] == 'media' ? 'm.file' : 'm.text',
            'wedged': false,
            'can_retry': false,
            'created_at_ms': _t0,
          },
        if (_failedPending != null) _failedPending!,
      ];

  @override
  Future<bool> cancelSend(String roomId, String localId) async {
    calls.add('cancelSend:$localId');
    final at = _queuedSends.indexWhere((q) => q['txn'] == localId);
    if (at < 0) return false;
    _queuedSends.removeAt(at);
    return true;
  }

  @override
  Future<String> abortPendingSend(String roomId, String txnId) async {
    calls.add('abortPendingSend:$txnId');
    final at = _queuedSends.indexWhere((q) => q['txn'] == txnId);
    if (at < 0) return 'not_found';
    _queuedSends.removeAt(at);
    return 'aborted';
  }

  @override
  Future<String> retryPendingSend(String roomId, String txnId) async {
    calls.add('retryPendingSend:$txnId');
    final failed = _failedPending;
    if (failed != null && failed['transaction_id'] == txnId) {
      _failedPending = null;
      _confirmQueued({'txn': txnId, 'kind': 'text', 'body': failed['body']});
      _incoming.add('__sync__');
      _wake();
      return 'retried';
    }
    final at = _queuedSends.indexWhere((q) => q['txn'] == txnId);
    if (at < 0) return 'not_found';
    _confirmQueued(_queuedSends.removeAt(at));
    _incoming.add('__sync__');
    _wake();
    return 'retried';
  }

  /// Pre-computed preview so headless tests do not hit the network.
  Future<Map<String, dynamic>?> fetchUrlPreview(String url) async => {
        'url': url,
        'title': 'Example page',
        'description': 'A preview',
      };
  /// A file with known bytes for the attachment the url names: a picture for
  /// an image and a video poster, the sticker picture, a plain blob else.
  @override
  Future<String?> decryptMedia(String jobId, String fileJson) async {
    final url = (jsonDecode(fileJson) as Map<String, dynamic>)['url'] as String;
    final kind = url.split('/').last.split('-').first;
    final bytes = switch (kind) {
      'image' => photo1Bytes,
      'poster' => photo2Bytes,
      'sticker' => stickerBytes,
      _ => Uint8List.fromList([1, 2, 3]),
    };
    final dir = _decrypted ??= Directory.systemTemp.createTempSync('bc_scn_media');
    final f = File('${dir.path}/$kind.bin')..writeAsBytesSync(bytes);
    return f.path;
  }
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The same backend with the wake capability of the Rust core: the app polls
/// on the wake instead of on the safety-net timer. Kept apart from
/// [_ChatBackend] so the plain double stays a backend WITHOUT the optional
/// interface, as every existing double is.
/// A microphone that only notes that it was started and stopped.
class _CountingRecorder extends RecordPlatform {
  _CountingRecorder(this.calls);
  final List<String> calls;

  @override
  Future<void> create(String recorderId) async {}
  @override
  Future<bool> isEncoderSupported(String recorderId, AudioEncoder encoder) async =>
      true;
  @override
  Future<void> start(String recorderId, RecordConfig config, {required String path}) async =>
      calls.add('record:start');
  @override
  Future<String?> stop(String recorderId) async {
    calls.add('record:stop');
    return null;
  }

  @override
  Stream<RecordState> onStateChanged(String recorderId) => const Stream.empty();
  @override
  Future<void> dispose(String recorderId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _WakingChatBackend extends _ChatBackend implements SyncWakeSource {
  _WakingChatBackend({super.signedIn});
}

/// A room with forty older messages under the three of [_ChatBackend].
class _LongHistoryBackend extends _WakingChatBackend {
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async {
    final latest = await super.getMessages(roomId, from: from, limit: limit);
    return BCMessagesResult([
      ...latest.events,
      for (var i = 0; i < 40; i++)
        BCEvent(
          '\$old$i',
          senderId: '@zara:localhost',
          senderName: 'Zara',
          body: 'older message $i',
          messageType: 'm.text',
          eventType: 'm.room.message',
          originServerTs: _t0 - i * 60000,
          status: BCEventStatus.sent,
        ),
    ], end: '');
  }
}

/// A room whose encryption was turned on after two messages; one more came in
/// clear afterwards.
class _TurnedOnBackend extends _WakingChatBackend {
  static BCEvent _message(int n, bool encrypted) => BCEvent.fromJson({
    'id': '\$m$n',
    'sender_id': '@yuki:localhost',
    'event_type': 'm.room.message',
    'message_type': 'm.text',
    'body': 'message $n',
    'origin_server_ts': 1700000000000 + n,
    'was_encrypted': encrypted,
  });

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult([
    _message(5, false),
    _message(4, true),
    BCEvent.fromJson({
      'id': '\$enc',
      'sender_id': '@yuki:localhost',
      'event_type': 'm.room.encryption',
      'state_key': '',
      'origin_server_ts': 1700000000003,
    }),
    _message(2, false),
    _message(1, false),
  ], end: '');

  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Room', isEncrypted: true);
}

/// The chat double with one member in the room: the room settings page shows
/// its members section (and the member search field under it) only when the
/// member list is not empty (`if (_memberCount > 0)`).
class _MembersChatBackend extends _WakingChatBackend {
  @override
  Future<List<BCUser>> getMembers(String roomId) async =>
      [BCUser('@yuki:localhost', displayName: 'Yuki')];
}

/// The chat double with a non-empty media archive: the media settings delete
/// button is enabled, so its confirmation dialog can be opened.
class _ArchiveChatBackend extends _WakingChatBackend {
  @override
  Future<int> mediaArchiveSize() async => 2048;

  @override
  Future<int> mediaCacheSize() async => 0;
}

/// The chat double whose profile reads fail: the account settings page shows
/// its server-unavailable banner, and its custom-fields read times out.
class _UnavailableProfileBackend extends _WakingChatBackend {
  @override
  Future<String> getOwnDisplayName() async =>
      throw Exception('server unavailable');

  @override
  Future<List<Map<String, String>>> listCustomProfileFields() async =>
      throw TimeoutException('custom profile fields');
}

// The member list with one other member: the ignore-user scenario opens that
// member's menu and asserts the ignore/unignore backend calls by their id.
class _MemberBackend implements MatrixBackend, LocalMembersSource {
  final calls = <String>[];
  static final _member = BCUser('@yuki:localhost', displayName: 'Yuki');

  @override
  String? get userId => '@testuser:localhost';

  @override
  bool get isLoggedIn => true;

  @override
  Future<List<BCUser>> getMembers(String roomId) async => [_member];

  @override
  Future<List<BCUser>> getMembersLocal(String roomId) async => [_member];

  @override
  Future<void> ignoreUser(String userId) async {
    calls.add('ignore:$userId');
  }

  @override
  Future<void> unignoreUser(String userId) async {
    calls.add('unignore:$userId');
  }

  @override
  Future<void> kickUser(String roomId, String userId, {String? reason}) async {
    calls.add('kick:$userId');
  }

  @override
  Future<void> unbanUser(String roomId, String userId) async {
    calls.add('unban:$userId');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

void _bigView(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _pumpRouter(WidgetTester tester, GoRouter router) async {
  await tester.pumpWidget(
    MaterialApp.router(
      // the app theme floats every snackbar; the "sent" toast sets a margin
      theme: ThemeData(
        snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
      ),
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _settle(WidgetTester tester) => tester.pumpAndSettle();

/// The sign-in screen with the hub inside the core answered in memory: the hub
/// opens from it with no account, agent or model key.
Fixture _hubLocalFixture([
  FakeHub Function() core = FakeHub.new,
  Size size = const Size(800, 1600),
  Future<void> Function(WidgetTester) settle = _settle,
]) {
  final saved = HubCore.instance;
  return Fixture(
    (tester) async {
      _bigView(tester, size);
      HubCore.instance = core().core();
      BareChatBackend.injectTestBackend(MockMatrixBackend());
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCLogin(),
        ),
      );
      await tester.pumpAndSettle();
    },
    settle,
    finish: () => HubCore.instance = saved,
  );
}

/// The hub page over a package with resource cards: [cards] of the three, a
/// page of them [pageSize] long; with [of] the core holds only these of that
/// many.
Fixture _hubResourcesFixture({
  required int cards,
  int pageSize = 100,
  int? of,
  Size size = const Size(800, 1600),
}) {
  final held = const [
    {'slug': 'check', 'type': 'component', 'degree': 1},
    {'slug': 'edge', 'type': 'host', 'degree': 1},
    {'slug': 'relay', 'type': 'service', 'degree': 2},
  ].take(cards).toList();
  final links = cards == 0
      ? const <Map<String, String>>[]
      : const [
          {'from': 'relay', 'rel': 'runs_on', 'to': 'edge'},
          {'from': 'check', 'rel': 'part_of', 'to': 'relay'},
        ];
  Map<String, Object?> resources(Map<String, dynamic> query) {
    var items = [
      for (final card in held)
        if ('${card['slug']}'.contains('${query['query'] ?? ''}') &&
            (query['type'] == null || card['type'] == query['type']))
          card,
    ];
    final around = query['around'] as String?;
    var total = items.length;
    if (around != null) {
      final center = around.isEmpty ? 'relay' : around;
      final near = {
        center,
        for (final l in links)
          if (l['from'] == center) l['to'] else if (l['to'] == center) l['from'],
      };
      items = [
        for (final card in held)
          if (card['slug'] == center) card,
        for (final card in held)
          if (card['slug'] != center && near.contains(card['slug'])) card,
      ];
      total = items.length;
    } else {
      items = items
          .skip(query['offset'] as int? ?? 0)
          .take(pageSize)
          .toList();
    }
    return {
      'all': of ?? held.length,
      'total': total,
      'held': held.length,
      'partial': of != null,
      if (around != null && items.isNotEmpty) 'center': items.first['slug'],
      'items': items,
      'edges': links,
      'kinds': [
        for (final card in held) {'type': card['type'], 'count': 1},
      ],
    };
  }

  return _hubLocalFixture(
    () => FakeHub()
      ..resources = resources
      ..packageWidgets = [
        {
          'type': 'ResourceMap',
          'role': 'resources',
          'data': resources({'around': ''}),
        },
        const {
          'type': 'LawsCard',
          'role': 'laws',
          'data': {
            'laws': ['one law'],
          },
        },
        const {
          'type': 'JournalRow',
          'role': 'journal',
          'data': {
            'lines': 1,
            'entries': [
              {'kind': 'note', 'text': 'one line'},
            ],
          },
        },
      ],
    size,
  );
}

/// The chat list with a connected hub the app has read once: its line says no
/// connection until the next exchange gets through.
Fixture _hubRowFixture([Map<String, Object?> verdict = const {}]) {
  final saved = HubCore.instance;
  final hub = FakeHub()
    ..state = {'state': 'offline', 'joined': true, 'at': null, ...verdict};
  final core = hub.core();
  return Fixture(
    (tester) async {
      _bigView(tester, const Size(800, 1600));
      HubCore.instance = core;
      BareChatBackend.injectTestBackend(MockMatrixBackend());
      await core.status();
      await _pumpRouter(
        tester,
        GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (context, state) =>
                  BCChatList(
                    rooms: [BCRoom('!r:localhost', name: 'Room')],
                    isLoggedIn: true,
                  ),
            ),
          ],
        ),
      );
    },
    _settle,
    sync: (tester) async {
      hub.stateAfterSync = {
        'state': 'synced',
        'joined': true,
        'at': DateTime(2000, 1, 2).millisecondsSinceEpoch ~/ 1000,
      };
      await core.sync();
      await core.status();
    },
    finish: () => HubCore.instance = saved,
  );
}

/// Fourteen projects, the first with more open tasks than one view holds.
FakeHub _manyProjects() {
  final hub = FakeHub()..projects.clear();
  for (var i = 0; i < 13; i++) {
    hub.projects['p$i'] = 'Project $i';
  }
  hub.projects['billing'] = 'Billing';
  for (var i = 0; i < 101; i++) {
    hub.tasks.add({'id': 't$i', 'title': 'task $i', 'project': 'p0', 'closed': false});
  }
  return hub;
}

Fixture _logoutFixture() {
  return Fixture((tester) async {
    _bigView(tester, const Size(800, 1600));
    // a stub backend: the scenario must not load the native core
    final mock = MockMatrixBackend();
    when(mock.logout).thenAnswer((_) async {});
    BareChatBackend.injectTestBackend(mock);
    await _pumpRouter(
      tester,
      GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => BCChatList(
              rooms: [
                BCRoom('!r:localhost', name: 'Room', membership: BCMembership.join),
              ],
              isLoggedIn: true,
            ),
          ),
          GoRoute(path: '/bc/login', builder: (context, state) => const BCLogin()),
        ],
      ),
    );
  }, _settle);
}

// Two accounts over a scripted live core: the switch goes through the app's own
// account sheet; wait-sync hands the new account one sync answer.
Future<void> pumpFrames(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Fixture _switchAccountFixture() {
  final core = SwitchCore(
    () => [BCRoom('!b:localhost', name: 'Room', membership: BCMembership.join)],
  );
  return Fixture(
    (tester) async {
      _bigView(tester, const Size(800, 1600));
      await setUpSwitch(core);
      await tester.runAsync(() => addSwitchAccounts(core));
      // no pumpAndSettle: a live core keeps the list's sync timers running
      await tester.pumpWidget(
        MaterialApp.router(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          routerConfig: GoRouter(
            routes: [
              GoRoute(path: '/', builder: (context, state) => const BCChatList()),
              GoRoute(
                path: '/bc/rooms',
                builder: (context, state) => const BCChatList(),
              ),
              GoRoute(
                path: accountSwitchingRoute,
                builder: (context, state) => const BCAccountSwitching(),
              ),
              GoRoute(
                path: '/bc/whatsnew',
                builder: (context, state) => const SizedBox(),
              ),
            ],
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 2));
    },
    pumpFrames,
    sync: (tester) async {
      core.nextPoll = BCSyncResult('b1', rooms: const []);
      core.wake!();
      await tester.pump(const Duration(milliseconds: 500));
    },
    finish: () {
      BareChatBackend().stopSync();
      tearDownSwitch();
    },
  );
}

// The member list with one other member; its long-press menu carries the
// Ignore/Unignore tiles the ignore-user scenario taps by their generated keys.
Fixture _memberListFixture({
  Size size = const Size(800, 1600),
  double textScale = 1,
}) {
  final backend = _MemberBackend();
  return Fixture((tester) async {
    _bigView(tester, size);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    BareChatBackend.injectTestBackend(backend);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
        ),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const Scaffold(body: BCMemberList(roomId: '!r:localhost')),
      ),
    );
    await tester.pumpAndSettle();
  }, _settle, calls: () => backend.calls);
}

/// The store side of the account switcher: which account's store was opened,
/// and the logout of the active one.
class _AccountsChatBackend extends _ChatBackend {
  String active = '';
  bool _loggedOut = false;

  _AccountsChatBackend() : super(signedIn: true);

  @override
  String? get userId => active;

  @override
  bool get isLoggedIn => !_loggedOut;

  @override
  Future<void> init({String? dbPath, required StoreKey storeKey}) async {
    active = AccountManager()
        .accounts
        .firstWhere((a) => a.dbPath == dbPath)
        .userId;
    calls.add('init:$active');
  }

  @override
  Future<BCStoreState> storeState(String dbPath) async =>
      BCStoreState(exists: false, encrypted: false, needsMigration: false);

  @override
  Future<void> wipeStore(String dbPath) async {}

  @override
  Future<void> logout() async {
    _loggedOut = true;
    calls.add('logout');
    await _hangLogout?.future;
  }
}

/// The chat list with two accounts registered, the second one active.
Fixture _accountSwitchFixture({bool fromSettings = false}) {
  final backend = _AccountsChatBackend();
  return Fixture((tester) async {
    _bigView(tester, Size(800, fromSettings ? 4000 : 1600));
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    AccountManager.resetForTest();
    BareChatBackend.enableTestMode();
    BareChatBackend.injectTestBackend(backend);
    await tester.runAsync(() async {
      for (final name in ['alice', 'bob']) {
        backend.active = '@$name:example.org';
        await AccountManager().addAccount(
          userId: backend.active,
          homeserver: 'https://example.org',
        );
      }
    });
    await _pumpRouter(
      tester,
      GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => fromSettings
                ? const BCUserSettings()
                : const BCChatList(rooms: [], isLoggedIn: true),
          ),
          AppRoutes.routes.whereType<GoRoute>().firstWhere(
                (r) => r.path == '/bc/login',
              ),
        ],
      ),
    );
    await _settle(tester);
  }, (tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }, finish: () {
    BareChatBackend().stopSync();
    AccountManager().disposeBackgroundSessionsForTest();
    AccountManager.resetForTest();
    BareChatBackend.disableTestMode();
  }, emit: backend.emit, calls: () => backend.calls);
}

/// The story calls of the core: a feed of two authors (another one, this
/// account), their items, and a record of what the app asked to change.
class _StoryBackend extends _ChatBackend {
  static const alice = '!alice:localhost';
  static const me = '!me:localhost';

  final Map<String, List<Map<String, dynamic>>> stories = {
    alice: [
      _item(r'$a1', '@alice:localhost', 'first story'),
      _item(r'$a2', '@alice:localhost', 'second story'),
    ],
    me: [_item(r'$m1', '@me:localhost', 'my story')],
  };

  static Map<String, dynamic> _item(String id, String sender, String text) => {
        'event_id': id,
        'sender': sender,
        'ts': _t0,
        'story_media_msgtype': 'm.image',
        'file': {'url': 'mxc://localhost/image-$id'},
        'overlay_text': text,
        'overlay_dx': 0.5,
        'overlay_dy': 0.3,
      };

  @override
  Future<List<Map<String, dynamic>>> storyFeed() async {
    calls.add('story-feed');
    return [
      for (final e in stories.entries)
        if (e.value.isNotEmpty)
          {
            'room_id': e.key,
            'user_id': e.value.first['sender'],
            'latest_ts': _t0,
            'has_unseen': true,
          },
    ];
  }

  @override
  Future<List<Map<String, dynamic>>> getStoryItems(String roomId) async {
    calls.add('story-items:$roomId');
    return [...stories[roomId]!];
  }

  @override
  Future<void> markStorySeen(String roomId, String eventId) async {
    calls.add('seen:$roomId:$eventId');
  }

  @override
  Future<void> deleteStory(String roomId, String eventId) async {
    calls.add('delete-story:$roomId:$eventId');
    stories[roomId]!.removeWhere((i) => i['event_id'] == eventId);
  }

  @override
  Future<String?> ensureStoryRoom() async => me;

  @override
  Future<String?> postStory(
    String roomId,
    List<int> data,
    String mimeType,
    String storyMediaMsgtype, {
    String? filename,
    String overlayText = '',
    double overlayDx = -1.0,
    double overlayDy = -1.0,
  }) async {
    calls.add(
      'post:$roomId:$storyMediaMsgtype:$filename:$overlayText:'
      '${overlayDx.toStringAsFixed(2)}:${overlayDy.toStringAsFixed(2)}',
    );
    return r'$posted';
  }
}

/// A device with a camera and a gallery: the file name says which one the app
/// asked.
class _StoryPicker extends ImagePickerPlatform {
  @override
  bool supportsImageSource(ImageSource source) => true;

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async =>
      XFile.fromData(photo1Bytes, path: '${source.name}.jpg');

  @override
  Future<XFile?> getVideo({
    required ImageSource source,
    CameraDevice preferredCameraDevice = CameraDevice.rear,
    Duration? maxDuration,
  }) async =>
      XFile.fromData(videoNoteBytes, path: 'clip.mp4');
}

/// The stories bar on a screen of its own. No screen of the app builds it at
/// present, so the fixture is its host: the add slot opens the composer. The
/// video thumbnail plugin never answers in a widget test, hence the override.
Fixture _storiesFixture() {
  final backend = _StoryBackend();
  ImagePickerPlatform? savedPicker;
  return Fixture((tester) async {
    _bigView(tester, const Size(800, 1600));
    savedPicker = ImagePickerPlatform.instance;
    ImagePickerPlatform.instance = _StoryPicker();
    BareChatBackend.injectTestBackend(backend);
    await _pumpRouter(
      tester,
      GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => Scaffold(
              body: StoriesBar(
                onAddStory: () => Navigator.of(context).push(
                  MaterialPageRoute<bool>(
                    builder: (_) => StoryComposerPage(
                      extractVideoThumbnailOverride: (_) async => null,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
    await _settle(tester);
  }, (tester) async {
    // bounded: a shown story advances by itself, so settling would run
    // through every story
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }, finish: () {
    if (savedPicker != null) ImagePickerPlatform.instance = savedPicker!;
  }, calls: () => backend.calls);
}

/// The chat list and room with link previews switched on.
Fixture _urlPreviewFixture() {
  final room = _chatListToRoomFixture(canEmit: true);
  return Fixture((tester) async {
    await AppState().setBool(SettingKeys.linkPreviews, true);
    await room.pump(tester);
  }, room.afterTap,
      finish: room.finish,
      emit: room.emit,
      sync: room.sync,
      calls: room.calls,
      web: () => MockClient((request) async => http.Response(
          '<html><head><title>Example page</title></head></html>', 200)));
}

Fixture _chatListToRoomFixture({bool canEmit = false, bool pickers = false, bool honorWithData = false, bool seedRecent = false, bool exitGuard = false, bool wide = false, bool seedScheduled = false, bool voice = false, bool lockedScheduled = false, bool atList = false, _WakingChatBackend? chat}) {
  final backend = chat ?? _WakingChatBackend();
  final armed = PickerArm();
  FilePicker? savedPicker;
  ImagePickerPlatform? savedImagePicker;
  return Fixture((tester) async {
    if (pickers) {
      // the document picker seam of the app (Linux goes through
      // LinuxFilePickerWithParent, the other platforms through FilePicker.platform)
      registerStickerFixtures();
      final fake = honorWithData ? WithDataHonoringFilePicker(armed) : ArmedFilePicker(armed);
      try {
        savedPicker = FilePicker.platform;
      } on Error {
        savedPicker = null; // never set in this process: nothing to restore
      }
      FilePicker.platform = fake;
      LinuxFilePickerWithParent.debugPickerOverride = fake;
      savedImagePicker = ImagePickerPlatform.instance;
      ImagePickerPlatform.instance = ArmedImagePicker(armed);
    }
    if (seedRecent) {
      final dir = Directory.systemTemp.createTempSync('bc_recent');
      final f = File('${dir.path}/recent.txt')..writeAsStringSync('hello');
      addTearDown(() { if (dir.existsSync()) dir.deleteSync(recursive: true); });
      await SentFileHistory.record(f.path, 'recent.txt', 'text/plain');
    }
    // wide: two columns, the chat beside the list
    _bigView(tester, Size(wide ? 1200 : 800, 1600));
    if (voice) {
      final before = RecordPlatform.instance;
      RecordPlatform.instance = _CountingRecorder(backend.calls);
      addTearDown(() => RecordPlatform.instance = before);
    }
    BareChatBackend.injectTestBackend(backend);
    await BareChatBackend().startSync();
    if (seedScheduled) {
      await AccountRecords.at('/docs/barechat.db').apply([
        RecordOp.put(
          AccountRecords.scheduledKind,
          's1',
          jsonEncode({
            'id': 's1',
            'roomId': '!r:localhost',
            'text': 'scheduled words',
            'sendAtMs': DateTime(2100).millisecondsSinceEpoch,
            'account': '@me:localhost',
          }),
        ),
      ]);
      await AppState().scheduledSend.load();
    }
    if (lockedScheduled) {
      (AccountRecords.at('/docs/barechat.db') as MemoryRecords).failure = 'no_key';
      await AppState().scheduledSend.load();
    }
    if (exitGuard) {
      // the app's own exit hook, on the test binding: the exit-app step asks
      // through the binding and the hook tears the backend down for real
      DesktopExitController().resetForTest();
      DesktopExitController().init();
    }
    await _pumpRouter(
      tester,
      GoRouter(
        // the real route of the list: there a wide window hosts the pane, and
        // closing a chat lands there
        initialLocation: atList ? '/bc/rooms' : '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => BCChatList(
              rooms: [
                BCRoom('!r:localhost', name: 'Room', membership: BCMembership.join),
              ],
              isLoggedIn: true,
            ),
          ),
          GoRoute(
            path: '/bc/rooms',
            builder: (context, state) => BCChatList(
              rooms: [
                BCRoom('!r:localhost', name: 'Room', membership: BCMembership.join),
              ],
              isLoggedIn: true,
            ),
          ),
          GoRoute(
            path: '/bc/rooms/:roomid',
            builder: (context, state) =>
                BCChatView(roomId: state.pathParameters['roomid']!),
          ),
        ],
      ),
    );
  }, (tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }, finish: () {
    if (lockedScheduled) {
      (AccountRecords.at('/docs/barechat.db') as MemoryRecords).failure = null;
      unawaited(AppState().scheduledSend.load());
    }
    if (exitGuard) DesktopExitController().resetForTest();
    BareChatBackend().stopSync();
    backend.dispose();
    if (pickers) {
      LinuxFilePickerWithParent.debugPickerOverride = null;
      if (savedPicker != null) FilePicker.platform = savedPicker!;
      if (savedImagePicker != null) ImagePickerPlatform.instance = savedImagePicker!;
    }
  },
      emit: backend.emit,
      arm: pickers
          ? (spec) {
              final i = spec.indexOf(':');
              final names = spec.substring(i + 1).split(',');
              switch (spec.substring(0, i)) {
                case 'files':
                  armed.files = names;
                case 'media':
                  armed.media = names;
                case 'camera':
                  armed.camera = names;
                default:
                  throw StateError('arm-picker: unknown picker in "$spec"');
              }
            }
          : null,
      calls: () => backend.calls,
      exitApp: exitGuard
          ? (tester) async {
              final response = await tester.binding.handleRequestAppExit();
              expect(
                response,
                AppExitResponse.exit,
                reason: 'the app must let the platform exit; a cancel keeps '
                    'the process alive after its window is gone',
              );
              await tester.pump();
            }
          : null,
      sync: (tester) => _driveUntil(tester, () => backend.synced));
}

// The sign-in form on a router whose chat list route is a plain page: the
// registration success navigates there. The stub backend records the register
// call (homeserver and user name) and accepts it.
Fixture _registerFixture() {
  final calls = <String>[];
  return Fixture((tester) async {
    _bigView(tester, const Size(400, 1400));
    final mock = MockMatrixBackend();
    when(() => mock.discoverHomeserver(any()))
        .thenAnswer((_) async => 'https://example.org');
    when(() => mock.register(any(), any(), any(),
        displayName: any(named: 'displayName'))).thenAnswer((inv) async {
      calls.add('register:${inv.positionalArguments[0]}|${inv.positionalArguments[1]}');
    });
    BareChatBackend.injectTestBackend(mock);
    await _pumpRouter(
      tester,
      GoRouter(routes: [
        GoRoute(path: '/', builder: (context, state) => const BCLogin()),
        GoRoute(
          path: '/bc/rooms',
          builder: (context, state) => const Scaffold(body: Text('rooms page')),
        ),
      ]),
    );
  }, (tester) async {
    // the submit button runs a spinner: bounded pumps, not pumpAndSettle; past the
    // 5 s budget of the post-sign-in bookkeeping, whose timer must not outlive the test
    for (var i = 0; i < 7; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
  }, finish: () => BareChatBackend().stopSync(), calls: () => calls);
}

// The app's own route table with a saved session: `/` redirects by the
// backend's login state, so a signed-in backend lands on the chat list.
Fixture _restartFixture() {
  final backend = _WakingChatBackend(signedIn: true);
  return Fixture((tester) async {
    _bigView(tester, const Size(800, 1600));
    BareChatBackend.injectTestBackend(backend);
    await BareChatBackend().startSync();
    await _pumpRouter(tester, GoRouter(routes: AppRoutes.routes));
  }, (tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }, finish: () => BareChatBackend().stopSync());
}

/// Secure storage in memory: the agent's API key lives here, and a restart
/// keeps it as the device's keystore does.
class _MemSecure extends FlutterSecureStorage {
  _MemSecure();
  final m = <String, String>{};
  @override
  Future<String?> read({required String key, dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async => m[key];
  @override
  Future<void> write({required String key, required String? value, dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async {
    m[key] = value!;
  }
  @override
  Future<void> delete({required String key, dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async {
    m.remove(key);
  }
}

/// The core boundary of the agent: the app's agent chat sends its model
/// request through the backend's `agentHttp`. This answers it like a model
/// provider that names itself: `answer from <model>` with the model the
/// request asked for, and records `agent-model:<model>` for every request.
class _AgentCoreBackend extends RustSdkBackend {
  _AgentCoreBackend(this.calls);
  final List<String> calls;

  late final AgentTransport _core = fakeCore(
    MockClient((req) async {
      final model = (jsonDecode(req.body) as Map<String, dynamic>)['model'] as String;
      calls.add('agent-model:$model');
      return http.Response(
        jsonEncode({
          'content': [
            {'type': 'text', 'text': 'answer from $model'},
          ],
        }),
        200,
      );
    }),
  );

  @override
  Future<Map<String, dynamic>> agentHttp(
    Map<String, dynamic> request, {
    Future<void>? abort,
  }) => _core.send(request, abort: abort);
}

/// A provider that names no default model; its model list is refused once and
/// given the second time.
class _ListingAgentBackend extends RustSdkBackend {
  var _listed = 0;

  late final AgentTransport _core = fakeCore(
    MockClient((req) async {
      if (req.method == 'GET') {
        if (_listed++ == 0) return http.Response('no', 500);
        return http.Response(
          jsonEncode({
            'data': [
              {'id': 'vendor/listed-model'},
            ],
          }),
          200,
        );
      }
      final model = (jsonDecode(req.body) as Map<String, dynamic>)['model'];
      return http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {'content': 'answer from $model'},
            },
          ],
        }),
        200,
      );
    }),
  );

  @override
  Future<Map<String, dynamic>> agentHttp(
    Map<String, dynamic> request, {
    Future<void>? abort,
  }) => _core.send(request, abort: abort);
}

Fixture _agentNoModelFixture() {
  final secure = _MemSecure()..m['agent_api_key_openrouter_v1'] = 'sk-test-fake';
  final savedStore = AgentStore.instance;
  return Fixture(
    (tester) async {
      _bigView(tester, const Size(800, 1600));
      BareChatBackend.injectTestBackend(_ListingAgentBackend());
      AgentStore.instance = AgentStore(secure: secure);
      await AgentStore.instance.saveSelection(AgentProvider.openrouter, '', null);
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(body: SingleChildScrollView(child: AgentListEntry())),
        ),
      );
      await tester.pumpAndSettle();
    },
    _settle,
    finish: () => AgentStore.instance = savedStore,
  );
}

/// An unencrypted room whose encryption the user can switch on; the call is
/// recorded.
class _PlainRoomBackend extends _MembersChatBackend {
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom('!r:localhost', name: 'Room', memberCount: 3);

  @override
  Future<void> enableEncryption(String roomId) async {
    calls.add('enableEncryption:$roomId');
  }
}

Fixture _roomSettingsEncryptionFixture() {
  final backend = _PlainRoomBackend();
  return Fixture((tester) async {
    _bigView(tester, const Size(1200, 3200));
    BareChatBackend.injectTestBackend(backend);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(body: BCRoomSettings(roomId: '!r:localhost')),
      ),
    );
    await tester.pumpAndSettle();
  }, _settle, calls: () => backend.calls, finish: backend.dispose);
}

/// No backup yet; enabling one is recorded.
class _BackupBackend extends _WakingChatBackend {
  @override
  Future<String> backupState() async => '{"enabled":false}';

  @override
  Future<void> enableBackup() async {
    calls.add('enableBackup');
  }
}

/// A favourite, a plain room and one quiet for forty days: one row per section.
Fixture _chatListSectionsFixture() {
  final backend = _WakingChatBackend();
  return Fixture((tester) async {
    _bigView(tester, const Size(1200, 2200));
    BareChatBackend.injectTestBackend(backend);
    await BareChatBackend().startSync();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCChatList(
          rooms: [
            BCRoom('!f:localhost', name: 'Fav', membership: BCMembership.join)
              ..isFavourite = true,
            BCRoom('!r:localhost', name: 'Plain', membership: BCMembership.join),
            BCRoom(
              '!q:localhost',
              name: 'Old',
              membership: BCMembership.join,
              latestEventTime: _t0 - 40 * 24 * 3600 * 1000,
            ),
          ],
          isLoggedIn: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }, _settle, finish: () {
    BareChatBackend().stopSync();
    backend.dispose();
  });
}

Fixture _agentSettingsAccessFixture() {
  // Its own store of allowed chats, made inside the test: the shared one keeps
  // a write chain that belongs to the zone of the first test that used it.
  final inner = _agentSettingsPresenceFixture(ownAccess: true);
  return Fixture((tester) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('agent_room_access_v1', '["!r:localhost"]');
    await inner.pump(tester);
  }, _settle, finish: inner.finish);
}

/// The profile name arrives only when the scenario says so.
class _SlowProfileBackend extends _WakingChatBackend {
  // Made at the first call, inside the test's fake-async zone: a completer of
  // the outer zone would never reach the page's listeners.
  late final name = Completer<String>();

  @override
  Future<String> getOwnDisplayName() => name.future;
}

Fixture _userSettingsLoadingFixture() {
  final backend = _SlowProfileBackend();
  return Fixture((tester) async {
    _bigView(tester, const Size(1200, 12000));
    BareChatBackend.injectTestBackend(backend);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(body: BCUserSettings()),
      ),
    );
    // not pumpAndSettle: the spinner turns until the answer. The second frame
    // is the page: the first one only loads the localizations.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }, _settle, sync: (tester) async {
    backend.name.complete('Yuki');
    await tester.pumpAndSettle();
  }, finish: backend.dispose);
}

Fixture _roomSettingsPresenceFixture() {
  final backend = _MembersChatBackend();
  return Fixture((tester) async {
    _bigView(tester, const Size(1200, 3200));
    BareChatBackend.injectTestBackend(backend);
    await BareChatBackend().startSync();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const Scaffold(body: BCRoomSettings(roomId: '!r:localhost')),
      ),
    );
    await tester.pumpAndSettle();
  }, _settle, finish: () {
    BareChatBackend().stopSync();
    backend.dispose();
  });
}

Fixture _chatListPresenceFixture() {
  final backend = _WakingChatBackend();
  return Fixture((tester) async {
    _bigView(tester, const Size(1200, 2200));
    BareChatBackend.injectTestBackend(backend);
    await BareChatBackend().startSync();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCChatList(
          rooms: [
            BCRoom('!r:localhost', name: 'Room', membership: BCMembership.join),
            // A second room with the same name, parked in the collapsed
            // Inactive section: the disambiguator tag is computed over every
            // known room, but only the active row is built, so the scenario
            // finds exactly one tag.
            BCRoom(
              '!q:localhost',
              name: 'Room',
              membership: BCMembership.join,
              latestEventTime: _t0 - 40 * 24 * 3600 * 1000,
            ),
          ],
          isLoggedIn: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }, _settle, finish: () {
    BareChatBackend().stopSync();
    backend.dispose();
  });
}

Fixture _agentSettingsPresenceFixture({bool ownAccess = false}) {
  final secure = _MemSecure()..m['agent_api_key_v1'] = 'sk-test-fake';
  final savedStore = AgentStore.instance;
  return Fixture((tester) async {
    _bigView(tester, const Size(1200, 2200));
    AgentStore.instance = AgentStore(secure: secure);
    BareChatBackend.injectTestBackend(_AgentCoreBackend(const []));
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(body: AgentSettingsPage(access: ownAccess ? AgentRoomAccess() : null)),
      ),
    );
    await tester.pumpAndSettle();
  }, _settle, finish: () {
    AgentStore.instance = savedStore;
  });
}

/// Presence: the account settings page with a backend whose profile reads
/// fail, semantics ids only.
Fixture _userSettingsPresenceFixture() {
  final backend = _UnavailableProfileBackend();
  return Fixture((tester) async {
    _bigView(tester, const Size(1200, 12000));
    BareChatBackend.injectTestBackend(backend);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(body: BCUserSettings()),
      ),
    );
    await tester.pumpAndSettle();
  }, _settle, finish: () {
    backend.dispose();
  });
}

/// The wide window's list of settings sections beside a page: a section leads
/// to its route.
Fixture _settingsNavFixture() {
  final backend = _UnavailableProfileBackend();
  return Fixture((tester) async {
    _bigView(tester, const Size(1400, 4000));
    BareChatBackend.injectTestBackend(backend);
    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: GoRouter(
          initialLocation: '/bc/settings',
          routes: [
            GoRoute(
              path: '/bc/settings',
              builder: (_, _) => const Scaffold(
                body: BCSettingsShell(section: '', child: BCUserSettings()),
              ),
            ),
            GoRoute(
              path: '/bc/settings/devices',
              builder: (_, _) => const Scaffold(
                body: BCSettingsShell(
                  section: 'devices',
                  child: Text('the devices page'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
  }, _settle, finish: backend.dispose);
}

/// The account settings page under a router, on a version that has notes.
Fixture _whatsNewFixture() {
  final backend = _UnavailableProfileBackend();
  return Fixture((tester) async {
    _bigView(tester, const Size(1200, 12000));
    BareChatBackend.injectTestBackend(backend);
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'barechat',
      version: kReleaseNotes.keys.first,
      buildNumber: '1',
      buildSignature: '',
    );
    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => const Scaffold(body: BCUserSettings()),
            ),
            GoRoute(
              path: '/bc/whatsnew',
              builder: (_, _) => const WhatsNewSheet(),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
  }, _settle, finish: backend.dispose);
}

/// Presence: the app settings page, semantics ids only.
Fixture _appSettingsPresenceFixture() {
  return Fixture((tester) async {
    _bigView(tester, const Size(1200, 6000));
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCAppSettings(),
      ),
    );
    await tester.pumpAndSettle();
  }, _settle);
}

/// Presence: the media settings page with a non-empty archive, so the delete
/// dialog can be opened, semantics ids only.
Fixture _mediaSettingsPresenceFixture() {
  final backend = _ArchiveChatBackend();
  return Fixture((tester) async {
    _bigView(tester, const Size(1200, 4000));
    BareChatBackend.injectTestBackend(backend);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(body: BCMediaSettings()),
      ),
    );
    await tester.pumpAndSettle();
  }, _settle, finish: () {
    backend.dispose();
  });
}

/// Presence: the wide-window shell with the room-list sidebar showing.
Fixture _adaptiveShellPresenceFixture() {
  return Fixture((tester) async {
    _bigView(tester, const Size(1200, 900));
    await AppState().setBool(SettingKeys.roomListSidebar, true);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: AdaptiveChatShell(
          sidebar: Text('sidebar'),
          chat: Text('chat'),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }, _settle);
}

/// Presence: the spaces rail (wide window, spaces sidebar on) around one
/// space with a child, so the tree row and its expand toggle exist beside the
/// rail's resize handle and collapse button.
Fixture _spacesSidebarPresenceFixture() {
  return Fixture((tester) async {
    _bigView(tester, const Size(1600, 1200));
    await AppState().setBool(SettingKeys.spacesSidebar, true);
    await AppState().setDouble(
      SettingKeys.spacesSidebarWidth,
      BCSpacesRailShell.defaultRailWidth,
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCSpacesRailShell(
          child: const SizedBox(key: Key('chat-content')),
          rail: BCSpacesSidebar(
            rooms: [
              BCRoom(
                '!space:s',
                name: 'Space',
                isSpace: true,
                spaceChildren: ['!child:s'],
              ),
              BCRoom('!child:s', name: 'Child'),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }, _settle);
}

/// The agent's rows in the chat list (an API key is saved): the real list
/// entry opens the real agent chat. The agent store is the app's singleton,
/// rebuilt on a restart over the same preferences and key storage. With
/// [router] the app starts from that route table (the real one: a start with
/// no session shows the sign-in form, and "continue without an account" opens
/// the shell the agent's rows are in).
/// An account with no rooms: the empty list, an agent without a key and a hub
/// that lives on the device.
Fixture _emptyAccountFixture() {
  final savedAgent = AgentStore.instance;
  final savedHub = HubCore.instance;
  Future<void> start(WidgetTester tester) async {
    AgentStore.instance = AgentStore(secure: _MemSecure());
    HubCore.instance = FakeHub().core();
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCChatList(rooms: [], isLoggedIn: true),
      ),
    );
    await _settle(tester);
  }

  return Fixture(
    (tester) async {
      _bigView(tester, const Size(800, 1600));
      BareChatBackend.injectTestBackend(MockMatrixBackend());
      await start(tester);
    },
    _settle,
    finish: () {
      AgentStore.instance = savedAgent;
      HubCore.instance = savedHub;
    },
    restart: (tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await start(tester);
    },
  );
}

Fixture _agentFixture({
  Widget Function()? home,
  GoRouter Function()? router,
  bool key = true,
  bool unreachable = false,
}) {
  final secure = _MemSecure();
  if (key) secure.m['agent_api_key_v1'] = 'sk-test-fake';
  final calls = <String>[];
  final backend = _AgentCoreBackend(calls);
  final savedStore = AgentStore.instance;
  Future<void> start(WidgetTester tester) async {
    AgentStore.instance = AgentStore(secure: secure);
    if (unreachable) {
      (DeviceRecords.instance as MemoryRecords).failure = 'no_key';
    }
    if (router != null) {
      await _pumpRouter(tester, router());
      return;
    }
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: home?.call() ??
            const Scaffold(body: SingleChildScrollView(child: AgentListEntry())),
      ),
    );
    await tester.pumpAndSettle();
  }

  return Fixture((tester) async {
    _bigView(tester, const Size(800, 1600));
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'chat.barechat.barechat',
      version: 'test-version',
      buildNumber: '1',
      buildSignature: '',
    );
    BareChatBackend.injectTestBackend(backend);
    await start(tester);
  }, _settle,
      finish: () {
        AgentStore.instance = savedStore;
        // the "continue without an account" choice is the app's, not the test's
        unawaited(AppState().setLocalMode(false));
      },
      calls: () => calls,
      restart: (tester) async {
        // the whole tree goes away, then the app starts on what was stored
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await start(tester);
      });
}

/// Drives the fake clock and the real event loop (the app's sync poll is a
/// fake-clock Timer plus awaits) until [done] holds; a hard cap fails loudly.
Future<void> _driveUntil(WidgetTester tester, bool Function() done) async {
  const maxRounds = 60;
  for (var i = 0; i < maxRounds && !done(); i++) {
    await tester.pump(const Duration(milliseconds: 120));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  if (!done()) {
    throw TestFailure(
      'the backend answer was not consumed after $maxRounds rounds of '
      'pump(120ms) plus a real event-loop turn',
    );
  }
  await tester.pump(const Duration(milliseconds: 120));
}

/// The model behind the outward-tool scenario: a question with "send" asks to
/// send a message to the room, "fail" is refused by the provider, the tool's
/// result and anything else get a plain answer.
MockClient _outwardModel() => MockClient((req) async {
      final messages =
          (jsonDecode(req.body) as Map<String, dynamic>)['messages'] as List;
      final last = (messages.last as Map<String, dynamic>)['content'];
      final asked = last is String
          ? last
          : [for (final b in last as List) (b as Map)['text']].join();
      if (asked.contains('fail')) return http.Response('{}', 500);
      final block = asked.contains('track')
          ? {
              'type': 'tool_use',
              'id': 'tool-${messages.length}',
              'name': 'hub_task_add',
              'input': {'title': 'tracked'},
            }
          : asked.contains('send')
          ? {
              'type': 'tool_use',
              'id': 'tool-${messages.length}',
              'name': 'send_message_to_contact',
              'input': {'room_id': '!r:localhost', 'text': 'see you'},
            }
          : {'type': 'text', 'text': 'understood'};
      return http.Response(jsonEncode({'content': [block]}), 200);
    });

/// The chat double with a second room that reads the same as the first.
class _SameNameBackend extends _WakingChatBackend {
  _SameNameBackend() : super(signedIn: true);

  @override
  Future<BCSyncResult?> syncPoll() async {
    final r = await super.syncPoll();
    if (r == null) return r;
    return BCSyncResult(
      r.nextBatch,
      rooms: [
        ...r.rooms,
        BCRoom('!other:localhost', name: 'Room', membership: BCMembership.join),
      ],
    );
  }
}

/// The app behind its lock: the PIN is stored and four wrong entries are
/// already counted, so the next one starts the pause.
Fixture _appLockFixture({required bool signedIn}) {
  final backend = _WakingChatBackend(signedIn: signedIn);
  return Fixture((tester) async {
    _bigView(tester, const Size(500, 1200));
    FlutterSecureStorage.setMockInitialValues({
      'barechat_app_lock_pin': '9999',
      'barechat_app_lock_failures': '${AppLockUseCase.freeAttempts}',
    });
    BareChatBackend.injectTestBackend(backend);
    PlatformInfos.supportsAppLockOverride = true;
    await AppState().setAppLockEnabled(true);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: AppLockGate(child: Scaffold(body: Text('inside'))),
      ),
    );
    await pumpFrames(tester);
  }, pumpFrames, calls: () => backend.calls, finish: () {
    PlatformInfos.supportsAppLockOverride = null;
    unawaited(AppState().setAppLockEnabled(false));
    backend.dispose();
  });
}

/// A hubd tool of the scripted hub: records its call, answers [reply].
class _HubTool extends AgentTool {
  _HubTool(this.name, this.calls, this.reply, {this.refusal});
  final HubError? refusal;
  @override
  final String name;
  final List<String> calls;
  final String reply;
  @override
  String get description => '';
  @override
  Map<String, dynamic> get inputSchema => const {};
  @override
  AgentToolSource get source => AgentToolSource.hub;
  @override
  String? objectId(Map<String, dynamic> args, String? result) =>
      hubAnswerId(result);
  @override
  Future<String> run(Map<String, dynamic> args) async {
    calls.add('$name:${args['title'] ?? ''}');
    if (refusal case final cause?) throw HubToolError(cause);
    return reply;
  }
}

/// The agent chat of a signed-in account with a room and a hub: the model asks
/// to send a message there, the user answers on the confirm card.
Fixture _agentOutwardFixture({HubError? hubRefusal}) {
  final backend = _SameNameBackend();
  final secure = _MemSecure()..m['agent_api_key_v1'] = 'sk-test-fake';
  final hub = <AgentTool>[
    _HubTool(
      'hub_task_add',
      backend.calls,
      '{"ok":true,"id":"created"}',
      refusal: hubRefusal,
    ),
  ];
  // the hub page reads the core: one task is already there
  final core = FakeHub()
    ..tasks.add(
        {'id': 't1', 'title': 'Open one', 'project': 'home', 'closed': false});
  final saved = HubCore.instance;
  return Fixture((tester) async {
    _bigView(tester, const Size(800, 1600));
    HubCore.instance = core.core();
    BareChatBackend.injectTestBackend(backend);
    await BareChatBackend().startSync();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: AgentChatView(
          client: AgentClient(fakeCore(_outwardModel())),
          store: AgentStore(secure: secure),
          extraTools: () async => hub,
        ),
      ),
    );
    await pumpFrames(tester);
  }, pumpFrames, calls: () => backend.calls, finish: () {
    HubCore.instance = saved;
    BareChatBackend().stopSync();
    backend.dispose();
  });
}

/// The signed-in chat list on a window of [size]; a new group is recorded with
/// its encryption choice.
class _ShellBackend extends _WakingChatBackend {
  _ShellBackend() : super(signedIn: true);

  @override
  Future<String> getOwnDisplayName() async => 'Me';

  @override
  Future<String> getOwnAvatarUrl() async => '';

  @override
  Future<String?> createRoom({
    String? name,
    String? topic,
    bool? isDm = false,
    List<String>? inviteUserIds,
    bool? encrypt,
  }) async {
    calls.add('createRoom:$name encrypt=$encrypt');
    return '!new:localhost';
  }
}

Fixture _shellFixture(Size size) {
  final backend = _ShellBackend();
  return Fixture((tester) async {
    _bigView(tester, size);
    BareChatBackend.injectTestBackend(backend);
    await BareChatBackend().startSync();
    await _pumpRouter(
      tester,
      GoRouter(
        initialLocation: '/bc/rooms',
        routes: [
          GoRoute(
            path: '/bc/rooms',
            builder: (context, state) => const BCChatList(),
          ),
        ],
      ),
    );
    await pumpFrames(tester);
  }, pumpFrames, calls: () => backend.calls, finish: () {
    BareChatBackend().stopSync();
    backend.dispose();
  });
}

/// The devices page of a signed-in account; reading the access token is
/// recorded.
class _TokenBackend extends _WakingChatBackend {
  _TokenBackend() : super(signedIn: true);

  @override
  String? get userId => '@me:localhost';

  @override
  Future<List<BCDevice>> getDevices(String userId) async =>
      [BCDevice(deviceId: 'THISDEVICE', displayName: 'This one', isVerified: true)];

  @override
  Future<List<Map<String, dynamic>>> verificationIncoming() async => [];

  @override
  Future<String?> getAccessToken() async {
    calls.add('getAccessToken');
    return 'syt_scripted_access_token_value';
  }
}

Fixture _accessTokenFixture() {
  final backend = _TokenBackend();
  return Fixture((tester) async {
    _bigView(tester, const Size(1200, 6000));
    BareChatBackend.injectTestBackend(backend);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCDevicesPage(),
      ),
    );
    await pumpFrames(tester);
  }, pumpFrames, calls: () => backend.calls, finish: backend.dispose);
}

/// The recover-backup page of an account whose recovery key nobody holds.
class _LostKeyBackend extends _BackupBackend implements HistoryBackupCapable {
  @override
  Future<Map<String, dynamic>> ensureHistoryBackup() async =>
      {'state': 'needs_recovery_key'};

  @override
  Future<Map<String, dynamic>> resetHistoryBackup() async {
    calls.add('resetHistoryBackup');
    return {'state': 'created', 'recovery_key': 'EsTx scripted new key'};
  }
}

/// An account whose key backup is active on this device.
class _KeyBackend extends _BackupBackend {
  @override
  Future<String> backupState() async => '{"enabled":true,"state":"Enabled"}';

  @override
  Future<Map<String, dynamic>> checkRecoveryKey(String key) async {
    calls.add('checkRecoveryKey:$key');
    return {'state': 'valid'};
  }

  @override
  Future<Map<String, dynamic>> newRecoveryKey() async {
    calls.add('newRecoveryKey');
    return {'state': 'created', 'recovery_key': 'EsTn NEW0 KEY0 0000'};
  }
}

Fixture _recoveryKeyFixture() {
  final backend = _KeyBackend();
  return Fixture((tester) async {
    FlutterSecureStoragePlatform.instance = TestFlutterSecureStoragePlatform(
      <String, String>{},
    );
    _bigView(tester, const Size(1200, 12000));
    BareChatBackend.injectTestBackend(backend);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCBackupPage(),
      ),
    );
    await tester.pumpAndSettle();
  }, _settle, calls: () => backend.calls, finish: backend.dispose);
}

/// The same page with a key the user has not confirmed as saved, already in
/// the secure storage.
Fixture _unsavedKeyFixture() {
  final backend = _KeyBackend();
  return Fixture((tester) async {
    FlutterSecureStoragePlatform.instance = TestFlutterSecureStoragePlatform(
      <String, String>{},
    );
    _bigView(tester, const Size(1200, 12000));
    BareChatBackend.injectTestBackend(backend);
    await BareChatBackend().keepRecoveryKey('EsTu UNSV KEY0 0000');
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCBackupPage(),
      ),
    );
    await tester.pumpAndSettle();
  }, _settle, calls: () => backend.calls, finish: backend.dispose);
}

Fixture _lostKeyFixture() {
  final backend = _LostKeyBackend();
  return Fixture((tester) async {
    FlutterSecureStoragePlatform.instance = TestFlutterSecureStoragePlatform(
      <String, String>{},
    );
    _bigView(tester, const Size(1200, 12000));
    BareChatBackend.injectTestBackend(backend);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCBackupPage(),
      ),
    );
    await tester.pumpAndSettle();
  }, _settle, calls: () => backend.calls, finish: backend.dispose);
}

/// The sign-in form on a wide window: a wrong password is refused.
Fixture _wideLoginFixture() {
  return Fixture((tester) async {
    _bigView(tester, const Size(1400, 1000));
    final mock = MockMatrixBackend();
    when(() => mock.discoverHomeserver(any()))
        .thenAnswer((_) async => 'https://example.org');
    when(() => mock.login(any(), any(), any())).thenAnswer(
      (_) async => throw Exception('403 Forbidden: M_FORBIDDEN wrong password'),
    );
    BareChatBackend.injectTestBackend(mock);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCLogin(),
      ),
    );
    await tester.pumpAndSettle();
  }, pumpFrames);
}

final Map<String, Fixture> fixtures = {
  'agent-outward-confirm': _agentOutwardFixture(),
  'app-lock-pause': _appLockFixture(signedIn: true),
  'app-lock-forgot-without-account': _appLockFixture(signedIn: false),
  'agent-hub-task-refused': _agentOutwardFixture(
    hubRefusal: const HubError('hub down', kind: 'offline'),
  ),
  'agent-chat-manage': _agentFixture(),
  'agent-setup': _agentFixture(key: false),
  'shell-wide': _shellFixture(const Size(1400, 4000)),
  'new-group': _shellFixture(const Size(800, 1600)),
  'access-token': _accessTokenFixture(),
  'backup-lost-key': _lostKeyFixture(),
  'backup-recovery-key': _recoveryKeyFixture(),
  'backup-unsaved-key': _unsavedKeyFixture(),
  'login-wide': _wideLoginFixture(),
  'peer-edit-history': _chatListToRoomFixture(canEmit: true),
  // wrong password: the sign-in call is refused by the stub backend
  'login': Fixture((tester) async {
    _bigView(tester, const Size(400, 1400));
    final mock = MockMatrixBackend();
    when(() => mock.discoverHomeserver(any()))
        .thenAnswer((_) async => 'https://example.org');
    when(() => mock.login(any(), any(), any())).thenAnswer(
      (_) async => throw Exception('403 Forbidden: M_FORBIDDEN wrong password'),
    );
    BareChatBackend.injectTestBackend(mock);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCLogin(),
      ),
    );
    await tester.pumpAndSettle();
  }, (tester) async {
    // the sign-in button runs a spinner: bounded pumps, not pumpAndSettle
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  }),
  // a new account: the sign-in form switched to registration; the stub backend
  // records the register call, and success opens the chat list route
  'register': _registerFixture(),
  'logout': _logoutFixture(),
  'logout-devices': _logoutFixture(),
  'switch-account': _switchAccountFixture(),
  // the chat list opens a room on the stub backend, which serves three messages
  'hub-row-status': _hubRowFixture(),
  // the repository no longer takes the key: the row and the page say so
  'hub-key-revoked': _hubRowFixture(const {
    'verdict': {'ok': false, 'kind': 'revoked', 'reason': 'key not accepted'},
  }),
  'open-room': _chatListToRoomFixture(),
  // a history longer than the screen, scrolled away from its newest message
  'sticky-day': _chatListToRoomFixture(chat: _LongHistoryBackend()),
  'scheduled-cancel': _chatListToRoomFixture(seedScheduled: true),
  'scheduled-unavailable': _chatListToRoomFixture(lockedScheduled: true),
  'exit-guard': _chatListToRoomFixture(exitGuard: true),
  // the same screens; a text typed into the composer and sent shows up as a bubble
  'send-message': _chatListToRoomFixture(),
  // addresses of chats and users sent as messages and tapped
  'link-answers': _chatListToRoomFixture(),
  'link-unknown-room': _chatListToRoomFixture(),
  // what appears by a message under the mouse, and a link clicked beside it
  'hover-actions': _chatListToRoomFixture(),
  // the open room gets a message from the other side with the next sync answer
  'receive-message': _chatListToRoomFixture(canEmit: true),
  // long-press a bubble, pick a quick reaction: the backend records it, the chip shows
  'reaction': _chatListToRoomFixture(),
  // a sent message is deleted through its menu and the confirmation; the backend redacts it
  'delete-own': _chatListToRoomFixture(),
  // media: a file and two images picked through the fake pickers and sent; the
  // backend records bytes and name. Received media: emitted with a sync answer.
  'attach-preparing': _chatListToRoomFixture(pickers: true),
  'composer-controls': _chatListToRoomFixture(pickers: true),
  'chat-back': _chatListToRoomFixture(),
  'chat-back-beside-list': _chatListToRoomFixture(wide: true, atList: true),
  'send-file': _chatListToRoomFixture(canEmit: true, pickers: true),
  'send-image': _chatListToRoomFixture(pickers: true),
  // a video note recorded through the fake front camera and sent: the backend records
  // bytes, name and the video-note flag
  'send-video-note': _chatListToRoomFixture(pickers: true),
  // the sticker manager imports a pack from a .zip made of the user's own photo; the picked
  // sticker is sent: the stub sees the upload bytes and the m.sticker event
  'send-sticker-own-photo': _chatListToRoomFixture(pickers: true, honorWithData: true),
  'send-sticker-from-jpeg-photo': _chatListToRoomFixture(pickers: true, honorWithData: true),
  'receive-file': _chatListToRoomFixture(canEmit: true),
  'receive-image': _chatListToRoomFixture(canEmit: true),
  'receive-video': _chatListToRoomFixture(canEmit: true),
  'receive-voice': _chatListToRoomFixture(canEmit: true),
  'receive-sticker': _chatListToRoomFixture(canEmit: true),
  // wave 1 of the media place: the same tables also run on the console driver
  'receive-archive': _chatListToRoomFixture(canEmit: true),
  'receive-nonlatin': _chatListToRoomFixture(canEmit: true),
  'receive-image-exif': _chatListToRoomFixture(canEmit: true),
  'receive-images-multi': _chatListToRoomFixture(canEmit: true),
  'receive-video-note': _chatListToRoomFixture(canEmit: true),
  'receive-file-large': _chatListToRoomFixture(canEmit: true),
  'send-archive': _chatListToRoomFixture(pickers: true),
  'send-nonlatin': _chatListToRoomFixture(pickers: true),
  'send-image-exif': _chatListToRoomFixture(pickers: true),
  'send-images-multi': _chatListToRoomFixture(pickers: true),
  'send-video': _chatListToRoomFixture(pickers: true),
  'send-sticker': _chatListToRoomFixture(pickers: true),
  'send-voice': _chatListToRoomFixture(pickers: true),
  'send-file-large': _chatListToRoomFixture(pickers: true),
  // wave 2 (offline/network): the same tables also run on the console driver,
  // except offline-send/cancel-upload, which are headless-only for now
  'net-cut': _chatListToRoomFixture(canEmit: true),
  'b-send-offline': _chatListToRoomFixture(canEmit: true),
  'net-restore': _chatListToRoomFixture(canEmit: true),
  'receive-after-restore': _chatListToRoomFixture(canEmit: true),
  'send-after-restore': _chatListToRoomFixture(),
  'offline-send': _chatListToRoomFixture(canEmit: true, pickers: true),
  'chat-encryption-strip': _chatListToRoomFixture(wide: true),
  'chat-encryption-turned-on': _chatListToRoomFixture(
    wide: true,
    chat: _TurnedOnBackend(),
  ),
  'send-retry-words': _chatListToRoomFixture(canEmit: true, pickers: true),
  'chat-send-later': _chatListToRoomFixture(),
  'chat-voice-hold': _chatListToRoomFixture(voice: true),
  'cancel-upload': _chatListToRoomFixture(canEmit: true, pickers: true),
  // a saved session: the real route table opens the chat list, not the login
  'restart': _restartFixture(),
  // a sent message is edited through its menu; the backend records the edit and reflects it
  'edit-own': _chatListToRoomFixture(pickers: true, seedRecent: true),
  // a sent message is reported through its menu + reason dialog; the backend records the reason
  'report-message': _chatListToRoomFixture(),
  // a member's long-press menu records the ignore/unignore backend calls
  'ignore-user': _memberListFixture(),
  // both member sheets where they do not fit: a desktop window and a small phone
  // with large text
  'member-sheets-desktop': _memberListFixture(size: const Size(1280, 720)),
  'member-sheets-phone': _memberListFixture(size: const Size(360, 640), textScale: 1.6),
  // the agent's rows in the chat list; the model request goes to a scripted core
  'agent-model-switch': _agentFixture(),
  'agent-new-dialog-no-model': _agentNoModelFixture(),
  'agent-conversation-kept': _agentFixture(),
  'agent-store-unavailable': _agentFixture(unreachable: true),
  'agent-store-start-over': _agentFixture(unreachable: true),
  // no account: the real start-up shows the sign-in form; its "continue without an
  // account" button opens the shell with the agent's rows
  'empty-account-rows': _emptyAccountFixture(),
  'agent-without-login': _agentFixture(
    router: () => GoRouter(routes: AppRoutes.routes),
  ),
  // presence: room settings screen (logged-in stub), semantics ids only
  'room-settings-presence': _roomSettingsPresenceFixture(),
  // presence: agent settings screen with saved key, semantics ids only
  'agent-settings-presence': _agentSettingsPresenceFixture(),
  // behaviour: keys, chat access, list sections, a slow profile, switching encryption on
  'agent-settings-keys': _agentSettingsPresenceFixture(),
  'agent-settings-access': _agentSettingsAccessFixture(),
  'chatlist-sections': _chatListSectionsFixture(),
  'user-settings-loading': _userSettingsLoadingFixture(),
  'room-settings-encryption': _roomSettingsEncryptionFixture(),
  // presence: chat list screen, semantics ids only
  'chatlist-presence': _chatListPresenceFixture(),
  // presence: settings screens (account, app, media) and the wide shell, ids only
  'user-settings-presence': _userSettingsPresenceFixture(),
  'session-export': _userSettingsPresenceFixture(),
  'settings-sections': _settingsNavFixture(),
  // the settings entry for the release notes of the installed version
  'whats-new': _whatsNewFixture(),
  'app-settings-presence': _appSettingsPresenceFixture(),
  'media-settings-presence': _mediaSettingsPresenceFixture(),
  'adaptive-shell-presence': _adaptiveShellPresenceFixture(),
  'account-switch-account': _accountSwitchFixture(),
  'account-switch-add': _accountSwitchFixture(),
  'account-switch-logout': _accountSwitchFixture(),
  'settings-account-switch': _accountSwitchFixture(fromSettings: true),
  'url-preview-dismiss': _urlPreviewFixture(),
  'story-view': _storiesFixture(),
  'story-delete': _storiesFixture(),
  'story-compose': _storiesFixture(),
  'story-compose-video': _storiesFixture(),
  // presence: the spaces rail with one space row, ids only
  'spaces-sidebar': _spacesSidebarPresenceFixture(),
  // the hub's key is lost to the secure storage: the page says so
  'hub-key-unavailable': _hubLocalFixture(
    () => FakeHub()
      ..keys.error = StateError('locked')
      ..state = {'state': 'offline', 'joined': true, 'key_storage': 'sealed'},
  ),
  // the hub without an account: add a task, close it
  'hub-task-text': _hubLocalFixture(() => FakeHub()..fullTexts = null),
  'hub-task-history': _hubLocalFixture(() => FakeHub()),
  'hub-local-tasks': _hubLocalFixture(
    () => FakeHub()
      ..cardFields = const {
        'status': 'in_progress',
        'priority': 'high',
        'assignee': 'writer',
        'updated': 86400,
      },
  ),
  // a card that waits and the package's graph of what it waits for
  'hub-board-graph': _hubLocalFixture(
    () => FakeHub()
      ..cardFields = const {'status': 'blocked'}
      ..packageWidgets = const [
        {
          'type': 'GraphView',
          'role': 'graph',
          'data': {
            'nodes': ['t1', 't2'],
            'edges': [
              {'from': 't1', 'to': 't2'},
            ],
          },
        },
      ],
  ),
  // a board the package describes: its own columns, a mark on the card
  'hub-board-columns': _hubLocalFixture(
    () => FakeHub()
      ..boardColumns = const [
        {
          'id': 'open',
          'title': {'en': 'Open'},
        },
        {
          'id': 'ci',
          'title': {'en': 'Awaiting build and tests'},
          'tone': 'wait',
        },
        {
          'id': 'closed',
          'title': {'en': 'Done'},
          'tone': 'done',
          'done': true,
        },
      ]
      ..cardFields = const {
        'column': 'ci',
        'marks': [
          {
            'text': {'en': 'queued, waiting 2 h'},
            'tone': 'wait',
          },
        ],
      },
  ),
  // the resource part and the plugin's `resources`, over a core that hands
  // over every card and over one that hands over its first ones only
  'hub-resources': _hubResourcesFixture(cards: 3),
  'hub-resources-empty': _hubResourcesFixture(cards: 0),
  // more participants than the strip shows
  'hub-presence-many': _hubLocalFixture(
    () => FakeHub()
      ..packageWidgets = [
        {
          'type': 'PresenceStrip',
          'role': 'presence',
          'data': {
            'people': [
              for (var i = 0; i < 40; i++) {'name': 'member-$i'},
            ],
          },
        },
      ],
  ),
  'hub-resources-screen': _hubResourcesFixture(cards: 3, pageSize: 2),
  'hub-resources-partial': _hubResourcesFixture(cards: 3, of: 221),
  'hub-resources-phone': _hubResourcesFixture(
    cards: 3,
    size: const Size(420, 900),
  ),
  // a connected hub whose package reports: a card under review and the report parts
  'hub-reports': _hubLocalFixture(
    () => FakeHub()
      ..cardFields = const {
        'column': 'review',
        'checks': ['agree', 'pending'],
      }
      ..state = {'state': 'synced', 'joined': true, 'at': 86400}
      ..packageWidgets = const [
        {
          'type': 'MorningReport',
          'role': 'morning',
          'data': {
            'closed_today': 2,
            'rows': [
              {'text': 'built'},
            ],
          },
        },
        {
          'type': 'WhatsNew',
          'role': 'whatsnew',
          'data': {
            'rows': [
              {'text': 'shipped'},
            ],
          },
        },
        {
          'type': 'TempoLine',
          'role': 'tempo',
          'data': {
            'closed': 1,
            'total': 3,
            'per_day': '0.3',
            'span': 3,
            'days': [0, 1, 0],
          },
        },
        {'type': 'MachinesPlate', 'role': 'machines', 'data': {'n': 2}},
      ],
  ),
  // a wide window: the new task field opens from the open column's head
  'hub-wide-add': _hubLocalFixture(FakeHub.new, const Size(1400, 1600)),
  // the hub without an account: connect a fleet hub by its invitation
  'hub-connect': _hubLocalFixture(
    () => FakeHub()
      ..joinFailsOnce = 'bad code'
      ..errorKinds['barechat_hub_join'] = 'record'
      ..stateAfterJoin = {'state': 'synced', 'joined': true}
      // the hub carries a plugin package whose view has a widget of its own
      ..packageWidgets = const [
        {'type': 'MetricSpark', 'role': 'metric', 'data': {'values': [1, 3, 2], 'label': 'package'}},
      ],
  ),
  // the app is opened while a first load waits for its next attempt
  'hub-load-resumes': _hubLocalFixture(
    () => FakeHub()
      ..state = {
        'state': 'joining',
        'joined': false,
        'attempt': 1,
        'retry_at': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 300,
        'phase': 'download',
        'received': 5 << 20,
        'verdict': {'ok': false, 'kind': 'offline', 'reason': 'the connection was lost'},
      }
      ..stateAfterSync = {
        'state': 'joining',
        'joined': false,
        'attempt': 2,
        'retry_at': null,
        'phase': 'download',
        'received': 12 << 20,
      },
    const Size(800, 1600),
    // the bar of a running download never settles: a fixed run of frames
    (tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    },
  ),
  // the join call is still in its first exchange when the files are already here
  'hub-first-load-opens': _hubLocalFixture(
    () => FakeHub()
      ..joining = Completer<void>()
      ..stateDuringJoin = {
        'state': 'syncing',
        'joined': true,
        'phase': 'download',
        'received': 4096,
      },
    const Size(800, 1600),
    // the header turns while the exchange runs: a fixed run of frames
    (tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    },
  ),
  // the hub with many projects: find one by name, on a narrow screen and a wide
  'hub-find-project-narrow': _hubLocalFixture(
    _manyProjects,
    const Size(400, 800),
  ),
  'hub-find-project-wide': _hubLocalFixture(_manyProjects, const Size(1000, 16000)),
  // presence: the agent MCP page from its default state, connected to a
  // scripted in-memory server: the tool list, the arguments dialog and the
  // confirmation dialog; the server's first call fails (the error line), the
  // second answers (the result line). No process is started.
  'agent-mcp-presence': Fixture((tester) async {
    _bigView(tester, const Size(1200, 2400));
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: McpPage(connector: (cfg) async => _ScriptedMcpTransport()),
      ),
    );
    await tester.pumpAndSettle();
  }, _settle),
  // presence: the backup page in its default state, no backup active
  'backup-presence': Fixture((tester) async {
    _bigView(tester, const Size(1200, 12000));
    // The core always answers with the flag; without a backend the page knows
    // neither state and rightly shows no chip.
    BareChatBackend.injectTestBackend(_BackupBackend());
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCBackupPage(),
      ),
    );
    await tester.pumpAndSettle();
  }, _settle),
  // the full reset asks and names the hub's unsent changes
  'startup-error-reset-unsent': Fixture((tester) async {
    _bigView(tester, const Size(800, 1600));
    await tester.pumpWidget(
      StartupErrorApp(
        error: 'boom',
        onRetry: () {},
        onReset: () async {},
        hubUnsent: () async => true,
      ),
    );
    await tester.pumpAndSettle();
  }, _settle),
  // presence: the start-up error screen with its cause line and both ways out
  'startup-error-presence': Fixture((tester) async {
    _bigView(tester, const Size(800, 1600));
    await tester.pumpWidget(
      StartupErrorApp(error: 'boom', onRetry: () {}, onReset: () async {}),
    );
    await tester.pumpAndSettle();
  }, _settle),
};

/// In-memory MCP server for the MCP page scenario: one tool; the first
/// tools/call fails (an error text), the next answers with a text. Every
/// request is answered on a microtask, so pumpAndSettle drives the page to
/// its next state; no process is started.
class _ScriptedMcpTransport implements McpTransport {
  final _out = StreamController<String>();
  int _calls = 0;

  @override
  Stream<String> get lines => _out.stream;

  @override
  void send(String line) {
    final m = jsonDecode(line) as Map<String, dynamic>;
    final id = m['id'];
    if (id == null) return;
    final Object result;
    switch (m['method']) {
      case 'initialize':
        result = {
          'protocolVersion': McpClient.protocolVersion,
          'capabilities': {'tools': <String, dynamic>{}},
          'serverInfo': {'name': 'scripted', 'version': '0'},
        };
      case 'tools/list':
        result = {
          'tools': [
            {
              'name': 'hub_send',
              'description': 'Send a message',
              'inputSchema': {'type': 'object'},
            },
          ],
        };
      case 'tools/call':
        result = ++_calls == 1
            ? {
                'isError': true,
                'content': [
                  {'type': 'text', 'text': 'server said no'},
                ],
              }
            : {
                'content': [
                  {'type': 'text', 'text': 'ran hub_send'},
                ],
              };
      default:
        result = <String, dynamic>{};
    }
    scheduleMicrotask(
      () => _out.add(
        jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}),
      ),
    );
  }

  @override
  Future<void> close() async {
    if (!_out.isClosed) await _out.close();
  }
}

Finder _find(Step s, String sid) {
  if (s.byKey) {
    final param = s.param;
    final key = param == null
        ? keysBySemanticsId[sid]
        : keyFactoriesBySemanticsId[sid]?.call(param);
    if (key == null) throw TestFailure('step ${s.id}: no key for $sid');
    return find.byKey(key);
  }
  return find.bySemanticsIdentifier(sid);
}

/// The widget a tap or long-press hits: the one carrying the semantics id, or
/// with a value the text of that value inside it (several bubbles share an id).
Finder _target(Step s, String sid) {
  final v = s.value;
  if (v == null) return _find(s, sid);
  // `nth:<i>`: the i-th (0-based, in tree order) of several widgets sharing the id
  // (the tiles of the sticker manager have no text of their own)
  if (v.startsWith('nth:')) {
    final all = _find(s, sid);
    final i = int.parse(v.substring(4));
    if (all.evaluate().length <= i) {
      throw TestFailure('step ${s.id}: no widget number $i with id $sid');
    }
    return all.at(i);
  }
  final hit = find.descendant(of: _find(s, sid), matching: find.text(v));
  if (hit.evaluate().isEmpty) {
    throw TestFailure('no "$v" text inside the widget with id $sid');
  }
  return hit.first;
}

/// Long-press as assistive technology does it: the long-press action of the
/// nearest enclosing semantics node that offers one. A pointer long-press on
/// message text is taken by the text selection, never by the bubble's menu.
void _longPress(WidgetTester tester, Step s, Finder target) {
  SemanticsNode? node = tester.getSemantics(target);
  while (node != null && !node.getSemanticsData().hasAction(SemanticsAction.longPress)) {
    node = node.parent;
  }
  if (node == null) {
    throw TestFailure('nothing around ${s.sid} offers a long-press action');
  }
  tester.binding.renderViews.single.owner!.semanticsOwner!.performAction(
    node.id,
    SemanticsAction.longPress,
  );
}

String _text(Step s, Map<String, String> english) {
  final key = s.l10nKey;
  if (key != null) {
    final text = english[key];
    if (text == null) {
      throw TestFailure('step ${s.id}: l10n key $key has no plain English string');
    }
    return text;
  }
  final v = s.value;
  if (v == null) throw TestFailure('step ${s.id}: no l10n-key and no value');
  return v;
}

String _sha256OfFile(String path) => sha256Hex(File(path).readAsBytesSync());

/// expect-media: the bubbles named by the step's semantics id show the media
/// kind in the value `<kind>[|<sha256 of the file shown>]`: image, sticker and
/// video (its poster) draw a picture read from the file the core handed back;
/// when the value carries a sha256, the bytes must hash to it (the schema
/// declares the sha optional: an old table without one checks the picture
/// only); file shows the file row; audio shows the voice player. The text of a
/// row (name, size) is checked by expect-text steps.
void _expectMedia(WidgetTester tester, Step s, Map<String, String> english) {
  final parts = _text(s, english).split('|');
  final kind = parts[0];
  final sha = parts.length > 1 ? parts[1] : null;
  final bubbles = _find(s, s.sid!);
  Finder inBubble(Finder f) => find.descendant(of: bubbles, matching: f);
  // A Material Tooltip or the semantics-safe BCHoverTip carrying [message].
  Finder tipOf(String message) => find.byWidgetPredicate(
    (w) =>
        (w is Tooltip && w.message == message) ||
        (w is BCHoverTip && w.message == message),
  );
  void pictureIs() {
    final imgs = inBubble(find.byType(Image));
    expect(imgs, findsWidgets, reason: '$kind: a picture in the bubble');
    final providers = tester.widgetList<Image>(imgs).map((i) => i.image).toList();
    for (final provider in providers) {
      if (provider is! FileImage) {
        throw TestFailure('$kind: the picture is not read from a file: $provider');
      }
      if (sha != null) {
        expect(_sha256OfFile(provider.file.path), sha, reason: '$kind: bytes of the picture shown');
      }
    }
    if (sha != null) {
      expect(providers, hasLength(1), reason: '$kind: one picture for a sha256');
    }
  }

  switch (kind) {
    case 'image':
      pictureIs();
      expect(inBubble(tipOf(english['chatViewStickerTapToViewTooltip']!)), findsNothing);
    case 'sticker':
      pictureIs();
      expect(inBubble(tipOf(english['chatViewStickerTapToViewTooltip']!)), findsOneWidget);
    case 'video':
      pictureIs();
      expect(inBubble(findGlyph(BCIcons.playCircle)), findsOneWidget);
    case 'file':
      expect(inBubble(findGlyph(BCIcons.file)), findsOneWidget);
      expect(inBubble(tipOf(english['openFile']!)), findsWidgets);
    case 'audio':
      expect(inBubble(findGlyph(BCIcons.mic)), findsOneWidget);
      expect(inBubble(find.byTooltip(english['voiceMessage']!)), findsWidgets);
      expect(inBubble(find.byTooltip(RegExp(r'^Play/pause voice message'))), findsOneWidget);
    default:
      throw TestFailure('expect-media: unknown kind $kind');
  }
}

/// The mouse of the running scenario, once a step hovered: it rests where it
/// was last put, and the taps after that are its clicks.
TestGesture? _mouse;

Future<void> _tap(WidgetTester tester, Finder target) async {
  final mouse = _mouse;
  if (mouse == null) {
    await tester.tap(target);
    return;
  }
  final at = tester.getCenter(target);
  await mouse.moveTo(at);
  await tester.pumpAndSettle();
  await mouse.down(at);
  await mouse.up();
  // the bubble waits out a second click before the first one counts
  await tester.pump(const Duration(milliseconds: 400));
}

/// Runs one step; any failure is reported with the step id.
Future<void> runStep(
  WidgetTester tester,
  Step s,
  Map<String, String> english,
  Future<void> Function(WidgetTester) afterTap, {
  void Function(String body)? emit,
  List<String> Function()? calls,
  Future<void> Function(WidgetTester)? sync,
  void Function(String spec)? arm,
  Future<void> Function(WidgetTester)? restart,
  Future<void> Function(WidgetTester)? exitApp,
}) async {
  try {
    if (!s.wired) throw TestFailure('no widget carries the semantics id (wired=no)');
    final sid = s.sid;
    switch (s.action) {
      case 'enter-text':
        await tester.enterText(_find(s, sid!), s.value ?? '');
        // The app debounces its own reaction to typing (the chat list's search
        // field waits 250 ms): let that timer fire before the next step reads.
        await tester.pump(const Duration(milliseconds: 300));
      case 'tap':
        // a long menu or dialog may extend past the viewport
        await tester.ensureVisible(_target(s, sid!));
        await tester.pump();
        await _tap(tester, _target(s, sid!));
        await afterTap(tester);
      case 'hover':
        await tester.ensureVisible(_target(s, sid!));
        await tester.pump();
        var mouse = _mouse;
        if (mouse == null) {
          mouse = _mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: Offset.zero);
        }
        await mouse.moveTo(tester.getCenter(_target(s, sid)));
        await afterTap(tester);
      case 'long-press':
        _longPress(tester, s, _target(s, sid!));
        await afterTap(tester);
      case 'hold':
        await tester.longPress(_target(s, sid!));
        await afterTap(tester);
      case 'swipe':
        await tester.drag(_target(s, sid!), const Offset(-600, 0));
        await afterTap(tester);
      case 'scroll':
        // the value is the distance here, not a text to pick the widget by
        await tester.drag(_find(s, sid!), Offset(0, double.parse(s.value!)));
        await afterTap(tester);
      case 'expect-present':
        expect(_find(s, sid!), findsOneWidget);
      case 'expect-absent':
        // with a text (value or l10n-key) the widget may exist but must not show it
        if (s.value == null && s.l10nKey == null) {
          expect(_find(s, sid!), findsNothing);
        } else {
          final text = find.text(_text(s, english), findRichText: true);
          expect(
            sid == null ? text : find.descendant(of: _find(s, sid), matching: text),
            findsNothing,
          );
        }
      case 'backend-emit':
        final send = emit;
        if (send == null) {
          throw TestFailure('this scenario\'s backend cannot emit a message');
        }
        final body = _text(s, english);
        send(body);
        if (body.startsWith('control:')) {
          await afterTap(tester);
          return;
        }
        if (RegExp(r'^m\.(image|file|video|audio|sticker)\|').hasMatch(body)) {
          // a media event shows no text of its own to wait for: let the sync answer arrive
          final drive = sync;
          if (drive == null) throw TestFailure('this scenario\'s backend has no sync to wait for');
          await drive(tester);
          await afterTap(tester);
          return;
        }
        // The backend answer is consumed by the app's sync poll (a fake-clock
        // Timer plus awaits that may need the real event loop), so a fixed
        // number of pumps races on a loaded host. Drive both the fake clock and
        // the real loop until the message is on screen; a hard cap fails loudly.
        const maxRounds = 60;
        var shown = false;
        for (var i = 0; i < maxRounds && !shown; i++) {
          await tester.pump(const Duration(milliseconds: 120));
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          shown = find.text(body, findRichText: true).evaluate().isNotEmpty;
        }
        if (!shown) {
          throw TestFailure(
            'the emitted message "$body" was not rendered after $maxRounds '
            'rounds of pump(120ms) plus a real event-loop turn',
          );
        }
        await afterTap(tester);
      case 'net-cut':
      case 'net-restore':
        final drive = emit;
        if (drive == null) {
          throw TestFailure('this scenario\'s backend cannot cut/restore the network');
        }
        drive('control:${s.action}');
        await afterTap(tester);
      case 'send-as-b':
        // the peer sends into the room; while cut the stub backend holds the
        // answer, so nothing is waited for on screen here
        final sendB = emit;
        if (sendB == null) {
          throw TestFailure('this scenario\'s backend cannot emit a message');
        }
        sendB(_text(s, english));
        await afterTap(tester);
      case 'tap-text':
        // a widget without a semantics id (a sheet tile, a text button): tapped by its text
        final target = find.text(_text(s, english));
        expect(target, findsOneWidget);
        await tester.ensureVisible(target);
        await tester.pump();
        await _tap(tester, target);
        await afterTap(tester);
      case 'restart-app':
        final again = restart;
        if (again == null) throw TestFailure('this scenario has no restart');
        await again(tester);
      case 'exit-app':
        final request = exitApp;
        if (request == null) throw TestFailure('this scenario has no exit');
        await request(tester);
      case 'arm-picker':
        final set = arm;
        if (set == null) throw TestFailure('this scenario has no fake picker');
        set(_text(s, english));
      case 'expect-media':
        _expectMedia(tester, s, english);
      case 'wait-sync':
        final drive = sync;
        if (drive == null) throw TestFailure('this scenario\'s backend has no sync to wait for');
        await drive(tester);
        await afterTap(tester);
      case 'expect-backend-call':
        final recorded = calls?.call();
        if (recorded == null) throw TestFailure('this scenario\'s backend records no calls');
        final want = _text(s, english);
        if (want.startsWith('count:')) {
          // count:<prefix>=<n>: exactly n recorded calls start with the prefix
          final i = want.lastIndexOf('=');
          final prefix = want.substring(6, i);
          expect(
            recorded.where((c) => c.startsWith(prefix)).length,
            int.parse(want.substring(i + 1)),
            reason: 'calls starting with "$prefix" in $recorded',
          );
        } else {
          expect(recorded, contains(want));
        }
      case 'expect-count':
        expect(_find(s, sid!), findsNWidgets(int.parse(_text(s, english))));
      case 'expect-text':
        final word = _text(s, english);
        var shown = sid == null
            ? find.text(word)
            : find.descendant(of: _find(s, sid), matching: find.text(word));
        // an element drawn as a picture says its word as the accessible name
        if (sid != null && shown.evaluate().isEmpty) {
          shown = find.descendant(
            of: _find(s, sid),
            matching: find.byWidgetPredicate(
              (w) => w is BCIcon && w.semanticLabel == word,
            ),
          );
        }
        expect(shown, findsWidgets);
      case 'check':
        final el = _find(s, sid!);
        expect(el, findsWidgets);
        switch (s.assertKind) {
          case 'text-not-equals':
            final texts = tester
                .widgetList<Text>(
                  find.descendant(of: el, matching: find.byType(Text)),
                )
                .map((t) => t.data ?? t.textSpan?.toPlainText())
                .toList();
            expect(texts, isNotEmpty);
            expect(texts, isNot(contains(_text(s, english))));
          case 'rect-inside':
            final outer = _find(s, s.within!);
            expect(outer, findsWidgets);
            final inner = tester.getRect(el.first);
            final box = tester.getRect(outer.first);
            expect(
              box.inflate(0.5).contains(inner.topLeft) &&
                  box.inflate(0.5).contains(inner.bottomRight),
              isTrue,
              reason: '$inner is not inside $box',
            );
          default:
            throw TestFailure('assert ${s.assertKind} is not implemented');
        }
      default:
        throw TestFailure('action ${s.action} is not implemented by this driver');
    }
  } on Object catch (e) {
    // a finder that matches nothing throws a FlutterError, not a TestFailure: it
    // is reported with the step id as well
    throw TestFailure('step ${s.id}: ${e is TestFailure ? e.message : e}');
  }
}

// A voice bubble creates an audio player while it builds; there is no audio
// plugin in a headless test, and its MissingPluginException lands
// asynchronously, sometimes after the scenario ended, failing it by timing
// alone. These silent platforms answer every player call with nothing.
class _QuietGlobalAudio extends GlobalAudioplayersPlatformInterface {
  @override
  Future<void> init() async {}
  @override
  Future<void> setGlobalAudioContext(AudioContext ctx) async {}
  @override
  Future<void> emitGlobalLog(String message) async {}
  @override
  Future<void> emitGlobalError(String code, String message) async {}
  @override
  Stream<GlobalAudioEvent> getGlobalEventStream() =>
      const Stream<GlobalAudioEvent>.empty();
}

class _QuietAudio extends AudioplayersPlatformInterface {
  @override
  Future<int?> getDuration(String playerId) async => null;
  @override
  Future<int?> getCurrentPosition(String playerId) async => null;
  @override
  Stream<AudioEvent> getEventStream(String playerId) =>
      const Stream<AudioEvent>.empty();
  // every other call is a Future<void> that does nothing
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

/// Recent base time: the chat list parks rooms idle for over 30 days in a
/// collapsed Inactive section, so fixture events must not be years old.
final int _t0 = DateTime.now().millisecondsSinceEpoch - 3600000;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GlobalAudioplayersPlatformInterface.instance = _QuietGlobalAudio();
  AudioplayersPlatformInterface.instance = _QuietAudio();
  final english = loadEnglish();

  setUpAll(() async {
    await initializeDateFormatting();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
    // packs imported by an earlier scenario live on in the AppState singleton
    await AppState().clearImportedPacks();
  });

  tearDown(BareChatBackend.resetBackend);

  final files = Directory(_stepsDir)
      .listSync()
      .whereType<File>()
      .where((f) => f.path.endsWith('.headless.g.tsv'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));

  // A step that names an identifier nobody produces proves nothing:
  // `expect-absent` passes whatever the screen shows, and a stand step only
  // turns red when the stand runs. The app attaches the identifiers in lib/; a
  // "hub" step reads the rows of the core's hub catalog, or is an action the
  // console driver performs itself on a tap.
  test('every widget a step names is produced by the app or the core', () {
    String camel(String s) => s.replaceAllMapped(
        RegExp(r'-(\w)'), (m) => m.group(1)!.toUpperCase());
    final schema = File('schema/barechat.xml').readAsStringSync();
    final names = <String, (String, String)>{};
    for (final screen in RegExp(r'<screen id="([^"]+)"[^>]*>(.*?)</screen>',
            dotAll: true)
        .allMatches(schema)) {
      for (final w in RegExp(r'<widget id="([^"]+)"[^>]*?semantics-id="([^"]+)"')
          .allMatches(screen[2]!)) {
        names[w[2]!] = (camel('-${screen[1]}'), camel(w[1]!));
      }
    }
    final app = [
      for (final f in Directory('lib').listSync(recursive: true))
        if (f is File &&
            f.path.endsWith('.dart') &&
            !f.path.contains('/generated/'))
          f.readAsStringSync(),
    ].join();
    final catalog =
        File('native/barechat_core/src/hub_catalog.rs').readAsStringSync();
    final rows = {
      for (final m in RegExp(r'(?:push\(|\()fleet_hub::([A-Z_]+)\b')
          .allMatches(catalog))
        'fleet-hub.${m[1]!.toLowerCase().replaceAll('_', '-')}',
    };
    final driver =
        File('tool/scenario/headless_runner.py').readAsStringSync();
    final actions = {
      for (final m in RegExp(r'^(HUB_\w+) = FLEET_HUB\["([^"]+)"\]',
              multiLine: true)
          .allMatches(driver))
        if (driver.contains('sid == ${m[1]}')) 'fleet-hub.${m[2]}',
    };
    bool attached(String id, bool byKey) {
      final (screen, widget) = names[id]!;
      final constant = byKey
          ? '${screen}Keys\\s*\\.\\s*$widget(ByKey)?\\b'
          : '${screen}Ids\\s*\\.\\s*$widget\\b';
      return RegExp(constant).hasMatch(app) || (!byKey && app.contains(id));
    }

    final unproduced = <String>{};
    var seen = 0;
    for (final step in RegExp(r'<step [^>]*/>').allMatches(schema)) {
      String? attr(String n) => RegExp(' $n="([^"]*)"').firstMatch(step[0]!)?[1];
      final id = attr('semantics-id');
      if (id == null) continue;
      seen++;
      for (final platform in attr('platforms')!.split(' ')) {
        final ok = platform == 'hub' && id.startsWith('fleet-hub.')
            ? rows.contains(id) ||
                (attr('action') == 'tap' && actions.contains(id))
            : attached(id, attr('by') == 'key');
        if (!ok) unproduced.add('$platform $id');
      }
    }
    expect(seen, isNot(0));
    expect(unproduced, isEmpty);
  });

  test('the generated headless step tables exist', () {
    expect(files, isNotEmpty);
  });

  // A scenario without its table is not run at all, and nothing would say so.
  test('every headless scenario of the schema has its step table', () {
    final schema = File('schema/barechat.xml').readAsStringSync();
    final declared = {
      for (final m in RegExp(r'<scenario id="([^"]+)"[^>]*>(.*?)</scenario>',
              dotAll: true)
          .allMatches(schema))
        if (RegExp(r'platforms="[^"]*\bheadless\b').hasMatch(m[2]!)) m[1]!,
    };
    final tables = {
      for (final f in files) f.uri.pathSegments.last.split('.').first,
    };
    expect(declared.difference(tables), isEmpty,
        reason: 'run python3 scripts/gen_schema.py');
  });

  void declareScenario(File f) {
    final scenario = f.uri.pathSegments.last.split('.').first;
    testWidgets('schema scenario $scenario', (tester) async {
      final fixture = fixtures[scenario];
      if (fixture == null) {
        throw TestFailure('scenario $scenario has no fixture in this test');
      }
      final handle = tester.ensureSemantics();
      final onError = FlutterError.onError;
      Future<void> run() async {
        await fixture.pump(tester);
        for (final s in loadSteps(f.readAsStringSync())) {
          await runStep(tester, s, english, fixture.afterTap,
              emit: fixture.emit, calls: fixture.calls, sync: fixture.sync,
              arm: fixture.arm, restart: fixture.restart,
              exitApp: fixture.exitApp);
        }
      }

      try {
        final web = fixture.web;
        await (web == null ? run() : http.runWithClient(run, web));
      } finally {
        FlutterError.onError = onError;
        await _mouse?.removePointer();
        _mouse = null;
        fixture.finish?.call();
        handle.dispose();
      }
    });
  }

  // The exit guard is declared last (the end of main): its teardown disposes
  // the app backend singleton for real, and a disposed ChangeNotifier cannot
  // be used by a later test in this process.
  File? exitGuardFile;
  for (final f in files) {
    if (f.path.endsWith('/exit-guard.headless.g.tsv')) {
      exitGuardFile = f;
    } else {
      declareScenario(f);
    }
  }

  group('sync wake', () {
    // The wake is an optional capability: a backend that does not implement
    // SyncWakeSource must sync on the safety net alone and must never be
    // asked for a wake listener (the class of the NoSuchMethodError this
    // file's plain double used to throw).
    testWidgets('a backend without the wake interface still syncs and stops',
        (tester) async {
      _bigView(tester, const Size(800, 1600));
      final backend = _ChatBackend();
      BareChatBackend.injectTestBackend(backend);
      await BareChatBackend().startSync();
      await tester.pump();
      final afterStart = backend.polls;
      expect(afterStart, greaterThan(0), reason: 'the first poll is immediate');
      // No wake source: the 2 s safety net keeps the loop going.
      await tester.pump(const Duration(milliseconds: 2100));
      expect(backend.polls, greaterThan(afterStart),
          reason: 'the safety net polls a backend without the wake interface');
      BareChatBackend().stopSync();
      await tester.pump();
      final afterStop = backend.polls;
      await tester.pump(const Duration(seconds: 5));
      expect(backend.polls, afterStop,
          reason: 'stop ends the loop and its timer');
    });
  });

  group('driver', () {
    Future<void> pumpDemo(WidgetTester tester) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              Semantics(identifier: LoginIds.error, child: const Text('boom')),
              SizedBox(
                width: 100,
                height: 40,
                child: Semantics(
                  identifier: LoginIds.signIn,
                  child: const Text('inner'),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    Step row(Map<String, String> c) => Step({
      'step': 's1',
      'wired': 'yes',
      for (final e in c.entries) e.key: e.value,
    });

    Future<void> noWait(WidgetTester t) async {}

    testWidgets('an unimplemented action fails with the step id', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpDemo(tester);
      await expectLater(
        runStep(tester, row({'action': 'relaunch-app'}), english, noWait),
        throwsA(
          isA<TestFailure>().having(
            (e) => e.message,
            'message',
            contains('step s1: action relaunch-app is not implemented'),
          ),
        ),
      );
      handle.dispose();
    });

    testWidgets('an unwired step fails with the step id', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpDemo(tester);
      await expectLater(
        runStep(
          tester,
          row({'action': 'expect-present', 'semantics-id': LoginIds.error, 'wired': 'no'}),
          english,
          noWait,
        ),
        throwsA(isA<TestFailure>()),
      );
      handle.dispose();
    });

    testWidgets('check text-not-equals and rect-inside pass and fail', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pumpDemo(tester);
      final notEq = {
        'action': 'check',
        'semantics-id': LoginIds.error,
        'assert': 'text-not-equals',
      };
      await runStep(tester, row({...notEq, 'value': 'other'}), english, noWait);
      await expectLater(
        runStep(tester, row({...notEq, 'value': 'boom'}), english, noWait),
        throwsA(isA<TestFailure>()),
      );
      final inside = {
        'action': 'check',
        'semantics-id': LoginIds.signIn,
        'assert': 'rect-inside',
      };
      await runStep(
        tester,
        row({...inside, 'within-semantics-id': LoginIds.signIn}),
        english,
        noWait,
      );
      await expectLater(
        runStep(
          tester,
          row({...inside, 'within-semantics-id': LoginIds.error}),
          english,
          noWait,
        ),
        throwsA(isA<TestFailure>()),
      );
      handle.dispose();
    });
  });

  if (exitGuardFile != null) declareScenario(exitGuardFile!);
}
