// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// A backend that can tell which file sends would be lost if it closed now,
/// and keep them: listed unsent in their chat, to be retried or discarded.
abstract class KeepsUnsentMedia {
  /// Waits up to [wait] for the sends to reach the queue, then writes the
  /// rest out as unsent; how many.
  Future<int> holdUnqueuedMedia(Duration wait);

  /// Keeps a file that never reached a send; false when it could not be.
  bool holdMedia(
    String roomId,
    List<int> data,
    String mimeType,
    String filename,
    String caption,
  );
}
