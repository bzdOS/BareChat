// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// purpose: Puts a list of rooms in the order the Rust core's chat list gives
///   (invites, favourites, active, inactive; each by the core's own rules), so
///   a screen that lists rooms other than the chat list itself (share target,
///   add-to-space picker, restart diagnostics) shows the chat list's order
///   without ordering anything in Dart.
/// input: the rooms, the signed-in user id and, when the account has a live
///   core, that core.
/// output: the rooms, core order first; a room the core's list does not show
///   (archived, a space's child) follows in the order it came in.
/// invariant: no room is added or dropped; with no core the input comes back
///   unchanged.
library;

import 'dart:convert';

import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/domain/chat_list_core_input.dart';
import 'package:barechat/barechat/domain/chat_list_state.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:flutter/foundation.dart';

/// Walks the core's rows once, then appends the rooms it did not name.
List<BCRoom> roomsInStateOrder(List<BCRoom> rooms, ChatListState state) {
  final byId = {for (final r in rooms) r.id: r};
  final out = <BCRoom>[];
  for (final v in state.all) {
    final r = byId.remove(v.id);
    if (r != null) out.add(r);
  }
  for (final r in rooms) {
    if (byId.containsKey(r.id)) out.add(r);
  }
  return out;
}

/// The core's chat-list state for [rooms]: the account's live model when
/// [live] has a session and names every room of [rooms], else a computation
/// over [rooms]; null when the core
/// gives no answer.
ChatListState? _coreState(
  List<BCRoom> rooms,
  String ownUser,
  RustSdkBackend? live,
) {
  const cfg = '{}';
  Map<String, dynamic>? answer;
  if (live != null) {
    try {
      final liveAnswer = live.chatListStateNow(cfg);
      // The live model is fed by sync ticks and room snapshots, so it can lack
      // a room the store already has (one just created or joined). A picker
      // must cover every room it is given: take the live answer only when it
      // names them all, else compute over the given rooms.
      final named = {for (final v in ChatListState.fromJson(liveAnswer).all) v.id};
      if (rooms.every((r) => named.contains(r.id))) answer = liveAnswer;
    } catch (e) {
      debugPrint('core chat list: live state unavailable: $e');
    }
  }
  try {
    answer ??= RustSdkBackend.chatListCompute(
      jsonEncode([for (final r in rooms) chatListRowJson(r)]),
      ownUser,
      cfg,
    );
  } catch (e) {
    debugPrint('core chat list: state unavailable: $e');
    return null;
  }
  return ChatListState.fromJson(answer);
}

/// The spaces of [rooms] nobody lists as a child, in the core's order
/// (display name, then id). Empty when the core gives no answer.
List<BCRoom> topLevelSpacesByCore(
  List<BCRoom> rooms, {
  String ownUser = '',
  RustSdkBackend? live,
}) {
  if (!rooms.any((r) => r.isSpace)) return const [];
  final state = _coreState(rooms, ownUser, live);
  if (state == null) return const [];
  final byId = {for (final r in rooms) r.id: r};
  return [
    for (final id in state.topLevelSpaces)
      if (byId[id] != null) byId[id]!,
  ];
}

/// purpose: The rooms a picker that posts into a room may offer: only rooms the
///   user has joined (a pending invite, a left or banned room cannot be posted
///   into), in the core's chat-list order.
/// input: the rooms, the signed-in user id and, when the account has a live
///   core, that core.
/// output: the joined rooms of [rooms], in the order [orderRoomsByCore] gives;
///   with no core the joined rooms come back in input order.
List<BCRoom> joinedRoomsInCoreOrder(
  List<BCRoom> rooms, {
  String ownUser = '',
  RustSdkBackend? live,
}) => orderRoomsByCore(
  [
    for (final r in rooms)
      if (r.membership == BCMembership.join) r,
  ],
  ownUser: ownUser,
  live: live,
);

/// Asks the core (the account's live model when [live] has a session, else a
/// computation over [rooms]) for the list under its default choices and
/// returns [rooms] in that order.
List<BCRoom> orderRoomsByCore(
  List<BCRoom> rooms, {
  String ownUser = '',
  RustSdkBackend? live,
}) {
  if (rooms.length < 2) return rooms;
  final state = _coreState(rooms, ownUser, live);
  return state == null ? rooms : roomsInStateOrder(rooms, state);
}
