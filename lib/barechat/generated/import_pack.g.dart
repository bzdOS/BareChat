// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
// GENERATED from requirements/import_pack.xml
// GENERATED CODE — DO NOT EDIT BY HAND.
// Source: requirements/import_pack.xml
// ignore_for_file: type=lint
enum ImportPackState { idle, picking, importing, done, error }
enum ImportPackEvent { bytesMissing, cancel, failed, picked, reset, start, succeeded }

/// State machine for import_pack.xml (generated).
class ImportPackMachine {
  ImportPackState _state = ImportPackState.idle;
  ImportPackState get state => _state;
  /// Last transition that was rejected by a guard (or null).
  ImportPackEvent? rejectedEvent;
  /// Fired on every accepted transition (subclass / hook).
  void Function(ImportPackState from, ImportPackEvent event, ImportPackState to)? onTransition;

  /// Subclasses override guards. Guard returns true to allow.
  bool guard(ImportPackEvent event) => true;
  bool dispatch(ImportPackEvent event) {
    final from = _state;
    final candidate = _table[(from, event)];
    if (candidate == null) return false;
    if (!guard(event)) { rejectedEvent = event; return false; }
    rejectedEvent = null;
    _state = candidate;
    onTransition?.call(from, event, candidate);
    return true;
  }
  static const Map<(ImportPackState, ImportPackEvent), ImportPackState> _table = {
    (ImportPackState.idle, ImportPackEvent.start): ImportPackState.picking,
    (ImportPackState.picking, ImportPackEvent.cancel): ImportPackState.idle,
    (ImportPackState.picking, ImportPackEvent.picked): ImportPackState.importing, // guard: bytes != null
    (ImportPackState.picking, ImportPackEvent.bytesMissing): ImportPackState.idle,
    (ImportPackState.importing, ImportPackEvent.succeeded): ImportPackState.done, // guard: count > 0
    (ImportPackState.importing, ImportPackEvent.failed): ImportPackState.error,
    (ImportPackState.done, ImportPackEvent.reset): ImportPackState.idle,
    (ImportPackState.error, ImportPackEvent.reset): ImportPackState.idle,
  };
}
