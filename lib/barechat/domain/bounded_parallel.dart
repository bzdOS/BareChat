// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// purpose: Run [action] for every item with at most [limit] actions in
/// flight at once. Items are started in list order; the future completes when
/// all have finished. An error thrown by [action] is the caller's to catch
/// inside [action]: it is not swallowed here.
Future<void> forEachBounded<T>(
  Iterable<T> items,
  int limit,
  Future<void> Function(T item) action,
) async {
  assert(limit > 0);
  final it = items.iterator;
  Future<void> worker() async {
    while (it.moveNext()) {
      await action(it.current);
    }
  }

  await Future.wait([for (var i = 0; i < limit; i++) worker()]);
}
