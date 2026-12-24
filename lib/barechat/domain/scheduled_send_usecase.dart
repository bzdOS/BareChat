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

  /// The account it was scheduled from: only that one sends it. Null on an
  /// entry saved before this was recorded; the person says whose it is.
  final String? account;
  const ScheduledMessage({
    required this.id,
    required this.roomId,
    required this.text,
    required this.sendAtMs,
    this.account,
  });

  ScheduledMessage sentFrom(String account) => ScheduledMessage(
    id: id,
    roomId: roomId,
    text: text,
    sendAtMs: sendAtMs,
    account: account,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'roomId': roomId,
    'text': text,
    'sendAtMs': sendAtMs,
    if (account != null) 'account': account,
  };

  factory ScheduledMessage.fromJson(Map<String, dynamic> j) => ScheduledMessage(
    id: j['id']?.toString() ?? '',
    roomId: j['roomId']?.toString() ?? '',
    text: j['text']?.toString() ?? '',
    sendAtMs: (j['sendAtMs'] as num?)?.toInt() ?? 0,
    account: j['account']?.toString(),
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
  final Set<String> _sending = {};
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

  /// Whether the account open now is the one [message] goes from.
  bool sendsNow(ScheduledMessage message) =>
      message.account != null &&
      _backend.isLoggedIn &&
      message.account == _backend.userId;

  /// Queue [text] to be sent into [roomId] at [sendAt] (local time), from
  /// [account] or else the account open now.
  Future<ScheduledMessage> schedule(
    String roomId,
    String text,
    DateTime sendAt, {
    String? account,
  }) async {
    final msg = ScheduledMessage(
      id: 'sched-${DateTime.now().microsecondsSinceEpoch}',
      roomId: roomId,
      text: text,
      sendAtMs: sendAt.millisecondsSinceEpoch,
      account: account ?? _backend.userId,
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

  /// The person's choice for an entry that does not say whose it is.
  Future<void> sendFromOpenAccount(String id) async {
    final i = _pending.indexWhere((m) => m.id == id);
    final account = _backend.userId;
    if (i < 0 || account == null || _pending[i].account != null) return;
    _pending[i] = _pending[i].sentFrom(account);
    await _persist();
    notifyListeners();
    await _tick();
  }

  /// The account left this device: what it had queued goes with it.
  Future<void> forgetAccount(String userId) async {
    _pending.removeWhere((m) => m.account == userId);
    final p = await SharedPreferences.getInstance();
    final kept = <String>[
      for (final s in p.getStringList(_prefsKey) ?? const <String>[])
        if (!_queuedBy(s, userId)) s,
    ];
    await p.setStringList(_prefsKey, kept);
    notifyListeners();
  }

  static bool _queuedBy(String stored, String userId) {
    try {
      return (jsonDecode(stored) as Map<String, dynamic>)['account'] == userId;
    } catch (_) {
      return false;
    }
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
    final due = _pending
        .where((m) => m.sendAtMs <= now && !_sending.contains(m.id))
        .toList();
    var sent = false;
    for (final m in due) {
      // Asked again for each: the account may be switched between two sends.
      if (!sendsNow(m)) continue;
      _sending.add(m.id);
      try {
        await _backend.sendMessage(
          m.roomId,
          jsonEncode({'body': m.text, 'msgtype': 'm.text'}),
        );
        _pending.removeWhere((q) => q.id == m.id);
        sent = true;
      } catch (e) {
        // It stays queued, listed and cancellable.
        debugPrint('Scheduled send failed for ${m.id}: $e');
      } finally {
        _sending.remove(m.id);
      }
    }
    if (!sent) return;
    await _persist();
    notifyListeners();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }
}
