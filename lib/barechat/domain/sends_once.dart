// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// A core that can send under a transaction id the caller keeps, so that
/// asking again with it, also after a restart, leaves one message in the room.
abstract class SendsOnce {
  Future<String?> sendMessageOnce(
    String roomId,
    String jsonContent,
    String transactionId,
  );
}
