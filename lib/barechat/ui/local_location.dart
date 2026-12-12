// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// The shell without a Matrix account (see local_home.dart).
const String localHomeRoute = '/bc/local';

/// One conversation of the agent open in it. The id is encoded, as a room's is
/// in room_location.dart, so nothing in it can end the path.
String localChatRoute(String conversationId) =>
    '$localHomeRoute/${Uri.encodeComponent(conversationId)}';
