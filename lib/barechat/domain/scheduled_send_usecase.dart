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
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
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

  /// Why it will not be sent as it is: the person retries or cancels it.
  final String? failure;

  /// How many times it was given up on; part of the transaction id, so a
  /// retry after that is a new request.
  final int round;
  const ScheduledMessage({
    required this.id,
    required this.roomId,
    required this.text,
    required this.sendAtMs,
    this.account,
    this.failure,
    this.round = 0,
  });

  /// The same for every attempt at this message, before and after a restart.
  String get transactionId => round == 0 ? 'bc-$id' : 'bc-$id-$round';

  ScheduledMessage _with({String? account, String? failure, int? round}) =>
      ScheduledMessage(
        id: id,
        roomId: roomId,
        text: text,
        sendAtMs: sendAtMs,
        account: account ?? this.account,
        failure: failure,
        round: round ?? this.round,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'roomId': roomId,
    'text': text,
    'sendAtMs': sendAtMs,
    if (account != null) 'account': account,
    if (failure != null) 'failure': failure,
    if (round != 0) 'round': round,
  };

  factory ScheduledMessage.fromJson(Map<String, dynamic> j) => ScheduledMessage(
    id: j['id']?.toString() ?? '',
    roomId: j['roomId']?.toString() ?? '',
    text: j['text']?.toString() ?? '',
    sendAtMs: (j['sendAtMs'] as num?)?.toInt() ?? 0,
    account: j['account']?.toString(),
    failure: j['failure']?.toString(),
    round: (j['round'] as num?)?.toInt() ?? 0,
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

  /// Attempts that ended without an answer, and when each entry is tried next.
  final Map<String, int> _attempts = {};
  final Map<String, DateTime> _notBefore = {};

  /// The pause after the n-th such attempt: doubling from the poll interval,
  /// at most an hour.
  @visibleForTesting
  static Duration pauseAfter(int attempts) {
    final pause = _pollInterval * (1 << (attempts - 1).clamp(0, 16));
    return pause > const Duration(hours: 1) ? const Duration(hours: 1) : pause;
  }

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
    _pending[i] = _pending[i]._with(account: account);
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

  /// The person's decision on one that was given up on.
  Future<void> retry(String id) async {
    final i = _pending.indexWhere((m) => m.id == id);
    if (i < 0) return;
    _pending[i] = _pending[i]._with();
    _attempts.remove(id);
    _notBefore.remove(id);
    await _persist();
    notifyListeners();
    await _tick();
  }

  Future<void> _tick() async {
    final now = DateTime.now();
    final due = _pending
        .where(
          (m) =>
              m.failure == null &&
              m.sendAtMs <= now.millisecondsSinceEpoch &&
              !(_notBefore[m.id]?.isAfter(now) ?? false) &&
              !_sending.contains(m.id),
        )
        .toList();
    for (final m in due) {
      // Asked again for each: the account may be switched between two sends.
      if (!sendsNow(m)) continue;
      _sending.add(m.id);
      try {
        await _send(m);
      } finally {
        _sending.remove(m.id);
      }
    }
  }

  Future<void> _send(ScheduledMessage m) async {
    try {
      await _backend.sendMessageOnce(
        m.roomId,
        jsonEncode({'body': m.text, 'msgtype': 'm.text'}),
        m.transactionId,
      );
    } on MessageQueuedException {
      // The core holds it now and delivers it; the chat shows it pending.
    } on MessageFailedException catch (e) {
      // Refused for good. One place keeps it: here, with the reason.
      try {
        await _backend.abortPendingSend(m.roomId, e.localId);
      } catch (error) {
        debugPrint('Scheduled send ${m.id}: not taken back: $error');
      }
      return _giveUp(m, e.reason);
    } on SessionClosedError {
      return;
    } catch (e) {
      debugPrint('Scheduled send failed for ${m.id}: $e');
      final refused = _refusedForGood(m.roomId, e);
      if (refused != null) return _giveUp(m, refused);
      final attempts = _attempts[m.id] = (_attempts[m.id] ?? 0) + 1;
      _notBefore[m.id] = DateTime.now().add(pauseAfter(attempts));
      return;
    }
    _pending.removeWhere((q) => q.id == m.id);
    await _persist();
    notifyListeners();
  }

  /// Why no later attempt can go through, or null when one can.
  String? _refusedForGood(String roomId, Object error) {
    if (error.toString().contains('M_FORBIDDEN')) return 'M_FORBIDDEN';
    final member = _backend.rooms.any(
      (r) => r.id == roomId && r.membership == BCMembership.join,
    );
    return _backend.hasSynced && !member ? 'not a member of the room' : null;
  }

  Future<void> _giveUp(ScheduledMessage m, String reason) async {
    final i = _pending.indexWhere((q) => q.id == m.id);
    if (i < 0) return;
    _pending[i] = _pending[i]._with(failure: reason, round: m.round + 1);
    await _persist();
    notifyListeners();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }
}
