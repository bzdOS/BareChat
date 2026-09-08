// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Modern Matrix Calls support (MSC3881/3895).
/// Wraps the existing VoIP plugin with matrix-rust-sdk compatible
/// call member event handling.

class CallConfig {
  static bool get experimentalVoip => true;
  static bool get enableNewCalls => true;
}
