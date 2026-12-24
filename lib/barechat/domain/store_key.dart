// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// What a store is opened with. Every opener states it: an encrypted store
/// opened without its key restores nothing and says nothing.
class StoreKey {
  const StoreKey(String this.value);

  /// No key, on purpose: a client with no store, or a store made (or left)
  /// unencrypted.
  const StoreKey.unencrypted() : value = null;

  final String? value;

  @override
  String toString() => value == null ? 'StoreKey.unencrypted' : 'StoreKey(..)';
}
