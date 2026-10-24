// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// purpose: REQ-CHAT-047 — local "Send Later" message scheduling.
///
/// Matrix has no native scheduled-send primitive (there's no wire-level way
/// to ask a homeserver to hold and later emit an event). This implements
/// the only thing a pure client CAN implement: a small queue of
/// {roomId, text, sendAtMs} entries, persisted to disk, checked by a timer
/// while this process is alive, and sent for real (via the normal
/// [BareChatBackend.sendMessage] path) once the scheduled time has passed.
///
/// Scope, explicitly: a scheduled message fires only while the app's Dart
/// isolate is actually running — foreground, or backgrounded with a live
/// process (the periodic sync/notification machinery already keeps one
/// alive on most platforms). If the OS has fully killed the process before
/// the scheduled time, nothing fires until the app is next opened, at which
/// point overdue entries are sent immediately rather than silently dropped.
/// True push-triggered scheduled send (a server or push-gateway component
/// that fires independently of any client process) is out of scope.
import 'dart:async';
import 'dart:convert';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One queued "send later" message.
class ScheduledMessage {
  final String id;
  final String roomId;
  final String text;
  final int sendAtMs;
  const ScheduledMessage({
    required this.id,
    required this.roomId,
    required this.text,
    required this.sendAtMs,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'roomId': roomId,
    'text': text,
    'sendAtMs': sendAtMs,
  };

  factory ScheduledMessage.fromJson(Map<String, dynamic> j) => ScheduledMessage(
    id: j['id']?.toString() ?? '',
    roomId: j['roomId']?.toString() ?? '',
    text: j['text']?.toString() ?? '',
    sendAtMs: (j['sendAtMs'] as num?)?.toInt() ?? 0,
  );
}

class ScheduledSendUseCase extends ChangeNotifier {
  final BareChatBackend _backend;
  ScheduledSendUseCase(this._backend);

  static const _prefsKey = 'scheduled_messages';
  static const _pollInterval = Duration(seconds: 15);

  final List<ScheduledMessage> _pending = [];
  List<ScheduledMessage> get pending => List.unmodifiable(_pending);
  List<ScheduledMessage> forRoom(String roomId) =>
      _pending.where((m) => m.roomId == roomId).toList();

  Timer? _ticker;
  bool _initialized = false;

  /// Load any previously-scheduled messages and start the check loop. Safe
  /// to call more than once (e.g. across account switches) — subsequent
  /// calls are no-ops once already initialized for this process.
  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    final p = await SharedPreferences.getInstance();
    final raw = p.getStringList(_prefsKey) ?? const [];
    _pending.clear();
    for (final s in raw) {
      try {
        _pending.add(
          ScheduledMessage.fromJson(jsonDecode(s) as Map<String, dynamic>),
        );
      } catch (_) {
        // drop corrupt entries rather than fail init
      }
    }
    notifyListeners();
    _ticker ??= Timer.periodic(_pollInterval, (_) => _tick());
    // Catch up on anything that came due while the app was closed.
    unawaited(_tick());
  }

  /// Queue [text] to be sent into [roomId] at [sendAt] (local time).
  Future<ScheduledMessage> schedule(
    String roomId,
    String text,
    DateTime sendAt,
  ) async {
    final msg = ScheduledMessage(
      id: 'sched-${DateTime.now().microsecondsSinceEpoch}',
      roomId: roomId,
      text: text,
      sendAtMs: sendAt.millisecondsSinceEpoch,
    );
    _pending.add(msg);
    await _persist();
    notifyListeners();
    return msg;
  }

  Future<void> cancel(String id) async {
    _pending.removeWhere((m) => m.id == id);
    await _persist();
    notifyListeners();
  }

  Future<void> _persist() async {
    final p = await SharedPreferences.getInstance();
    await p.setStringList(
      _prefsKey,
      _pending.map((m) => jsonEncode(m.toJson())).toList(),
    );
  }

  Future<void> _tick() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final due = _pending.where((m) => m.sendAtMs <= now).toList();
    if (due.isEmpty) return;
    for (final m in due) {
      _pending.remove(m);
      try {
        await _backend.sendMessage(
          m.roomId,
          jsonEncode({'body': m.text, 'msgtype': 'm.text'}),
        );
      } catch (e) {
        debugPrint('Scheduled send failed for ${m.id}: $e');
      }
    }
    await _persist();
    notifyListeners();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }
}
