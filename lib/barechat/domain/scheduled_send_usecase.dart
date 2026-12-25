// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// purpose: REQ-CHAT-047 — local "Send Later" message scheduling.
///
/// Matrix has no native scheduled-send primitive (there's no wire-level way
/// to ask a homeserver to hold and later emit an event). This implements
/// the only thing a pure client CAN implement: a small queue of
/// {roomId, text, sendAtMs} entries, kept in the records of the account they
/// go from (one without an account: of the device), checked by a timer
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

import 'package:barechat/barechat/app/account_records.dart';
import 'package:barechat/barechat/app/device_records.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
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

  /// Where 0.7.0 kept them, naming no account.
  static const _prefsKey = 'scheduled_messages';
  static const _unclaimedKind = 'scheduled_unclaimed';

  static const _pollInterval = Duration(seconds: 15);

  final List<ScheduledMessage> _pending = [];
  List<ScheduledMessage> get pending => List.unmodifiable(_pending);
  List<ScheduledMessage> forRoom(String roomId) =>
      _pending.where((m) => m.roomId == roomId).toList();

  Timer? _ticker;
  final Set<String> _sending = {};

  /// Sent or cancelled by this process: a read under way does not bring one back.
  final Set<String> _gone = {};

  final _reading = Serial();
  Set<String> _unavailable = {};

  /// Accounts whose queue cannot be read now (the device is locked, or their
  /// key is gone); '' for the entries that name no account. Theirs are neither
  /// listed nor sent, and nothing of theirs is erased.
  Set<String> get unavailable => Set.unmodifiable(_unavailable);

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
    await load();
    _ticker ??= Timer.periodic(_pollInterval, (_) => _tick());
    // Catch up on anything that came due while the app was closed.
    unawaited(_tick());
  }

  // START_SCHEDULED_LOAD
  /// purpose: one pass over the records of every account and of the device,
  ///   after moving what an older build left in the preferences. Asked at
  ///   start, and again while something is [unavailable].
  Future<void> load() => _reading.run(() async {
    final held = <String>{};
    try {
      await _moveFromPrefs();
    } on RecordsUnavailableException {
      held.add('');
    }
    final stores = await AccountRecords.stores(_backend.userId);
    for (final MapEntry(key: path, value: account) in stores.entries) {
      try {
        final rows = await AccountRecords.at(
          path,
        ).list(AccountRecords.scheduledKind);
        rows.values.forEach(_take);
      } on RecordsUnavailableException {
        held.add(account);
      }
    }
    try {
      final rows = await DeviceRecords.instance.list(_unclaimedKind);
      for (final entry in rows.entries) {
        // Claimed already: stopped between the two writes of that.
        if (_pending.any((m) => m.id == entry.key && m.account != null)) {
          await DeviceRecords.instance.apply([
            RecordOp.delete(_unclaimedKind, entry.key),
          ]);
        } else {
          _take(entry.value);
        }
      }
    } on RecordsUnavailableException {
      held.add('');
    }
    _unavailable = held;
    notifyListeners();
  });
  // END_SCHEDULED_LOAD

  void _take(String stored) {
    final ScheduledMessage m;
    try {
      m = ScheduledMessage.fromJson(jsonDecode(stored) as Map<String, dynamic>);
    } catch (_) {
      return;
    }
    if (_gone.contains(m.id) || _pending.any((q) => q.id == m.id)) return;
    _pending.add(m);
  }

  // START_SCHEDULED_MOVE
  /// purpose: move what 0.7.0 left in the preference into the device's records,
  ///   once; the person then says from which account each goes.
  Future<void> _moveFromPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    await DeviceRecords.instance.movePrefs(prefs, _unclaimedKind, [
      _prefsKey,
    ], () {
      final old = prefs.getStringList(_prefsKey) ?? const [];
      return [for (final (i, stored) in old.indexed) _fromPrefs(i, stored)];
    });
  }

  static List<String> _fromPrefs(int i, String stored) {
    try {
      final m = ScheduledMessage.fromJson(
        jsonDecode(stored) as Map<String, dynamic>,
      );
      return RecordOp.put(
        _unclaimedKind,
        m.id,
        jsonEncode(
          ScheduledMessage(
            id: m.id,
            roomId: m.roomId,
            text: m.text,
            sendAtMs: m.sendAtMs,
          ).toJson(),
        ),
      );
    } catch (_) {
      // Kept as it was, encrypted, rather than dropped.
      return RecordOp.put(DeviceRecords.unreadableKind, 'scheduled/$i', stored);
    }
  }
  // END_SCHEDULED_MOVE

  Future<DeviceRecords> _recordsOf(String? account) async {
    if (account == null) return DeviceRecords.instance;
    return await AccountRecords.of(account) ??
        (throw const RecordsUnavailableException('no_store'));
  }

  static String _kindOf(ScheduledMessage m) =>
      m.account == null ? _unclaimedKind : AccountRecords.scheduledKind;

  Future<void> _save(ScheduledMessage m) async => (await _recordsOf(m.account))
      .apply([RecordOp.put(_kindOf(m), m.id, jsonEncode(m.toJson()))]);

  Future<void> _erase(ScheduledMessage m) async => (await _recordsOf(
    m.account,
  )).apply([RecordOp.delete(_kindOf(m), m.id)]);

  /// [changed] in place of the entry of its id, once written; false when it
  /// could not be, and the entry stays as it was.
  Future<bool> _replace(ScheduledMessage changed) async {
    try {
      await _save(changed);
    } on RecordsUnavailableException {
      return false;
    }
    final i = _pending.indexWhere((m) => m.id == changed.id);
    if (i < 0) return false;
    _pending[i] = changed;
    notifyListeners();
    return true;
  }

  /// Whether the account open now is the one [message] goes from.
  bool sendsNow(ScheduledMessage message) =>
      message.account != null &&
      _backend.isLoggedIn &&
      message.account == _backend.userId;

  /// Queue [text] to be sent into [roomId] at [sendAt] (local time), from
  /// [account] or else the account open now. Throws
  /// [RecordsUnavailableException] when it could not be written: nothing is
  /// queued then.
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
    await _save(msg);
    _pending.add(msg);
    notifyListeners();
    return msg;
  }

  Future<void> cancel(String id) async {
    final m = _pending.where((q) => q.id == id).firstOrNull;
    if (m == null) return;
    try {
      await _erase(m);
    } on RecordsUnavailableException {
      return;
    }
    _gone.add(id);
    _pending.removeWhere((q) => q.id == id);
    notifyListeners();
  }

  /// The person's choice for an entry that does not say whose it is.
  Future<void> sendFromOpenAccount(String id) async {
    final i = _pending.indexWhere((m) => m.id == id);
    final account = _backend.userId;
    if (i < 0 || account == null || _pending[i].account != null) return;
    if (!await _replace(_pending[i]._with(account: account))) return;
    try {
      await DeviceRecords.instance.apply([
        RecordOp.delete(_unclaimedKind, id),
      ]);
    } on RecordsUnavailableException {
      // The next read drops it: the account's entry wins.
    }
    await _tick();
  }

  /// The account left this device: what it had queued goes with it, with the
  /// records of its store (AccountRecords.erase).
  void forgetAccount(String userId) {
    _pending.removeWhere((m) => m.account == userId);
    _unavailable.remove(userId);
    notifyListeners();
  }

  /// The person's decision on one that was given up on.
  Future<void> retry(String id) async {
    final i = _pending.indexWhere((m) => m.id == id);
    if (i < 0) return;
    if (!await _replace(_pending[i]._with())) return;
    _attempts.remove(id);
    _notBefore.remove(id);
    await _tick();
  }

  Future<void> _tick() async {
    if (_unavailable.isNotEmpty) await load();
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
      final attempts = _attempts[m.id] = (_attempts[m.id] ?? 0) + 1;
      _notBefore[m.id] = DateTime.now().add(pauseAfter(attempts));
      return;
    }
    _gone.add(m.id);
    _pending.removeWhere((q) => q.id == m.id);
    notifyListeners();
    try {
      await _erase(m);
    } on RecordsUnavailableException {
      // Read again after a restart it is sent under the same transaction id.
    }
  }

  Future<void> _giveUp(ScheduledMessage m, String reason) async {
    final i = _pending.indexWhere((q) => q.id == m.id);
    if (i < 0) return;
    final failed = _pending[i]._with(failure: reason, round: m.round + 1);
    // Shown at once; written when the records can be.
    _pending[i] = failed;
    notifyListeners();
    await _replace(failed);
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }
}
