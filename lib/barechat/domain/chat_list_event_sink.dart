// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_CHAT_LIST_EVENT_SINK
/// purpose: The core chat list's latest-event input. Dart is the one place a
///   chat-list preview is chosen (SyncUseCase._hydrateMissingPreviewsOnce +
///   RoomStore); the core keeps the event and its time only for the list's
///   order, so it takes the event Dart chose instead of choosing one itself.
/// input: roomId, and eventJson: the chosen event as the core's LatestEvent
///   object (chat_list_core_input.dart `chatListEventJson`).
/// output: a future that completes when the core took it (or had a real
///   preview already); it throws when the live core is unavailable.
/// sideEffects: mutates the account's chat list model; never blocks.
abstract interface class ChatListLatestEventSink {
  Future<void> chatListLatestEvent(String roomId, String eventJson);
}
// END_CHAT_LIST_EVENT_SINK
