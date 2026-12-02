// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_CORE_LOG_SOURCE
/// purpose: Value type for the native core's recent log lines, shown by the
///   debug log overlay.
// END_CORE_LOG_SOURCE

/// purpose: One core log line with its sequence number.
class CoreLogLine {
  /// purpose: Create a line.
  const CoreLogLine(this.seq, this.text);

  /// purpose: Strictly increasing number of the line, starting at 1.
  final int seq;

  /// purpose: Formatted log text.
  final String text;
}
