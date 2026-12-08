// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
#include "atk_key_listener_guard.h"

#include <atk/atk.h>

static void (*real_remove_key_event_listener)(guint) = nullptr;

static gboolean remove_now(gpointer key) {
  real_remove_key_event_listener(GPOINTER_TO_UINT(key));
  return G_SOURCE_REMOVE;
}

// The removal lands on the default context: the bridge's nested loop runs its
// own private context, so it can never dispatch this while GTK is still
// walking the listener list. Keys only grow, so a late removal never hits a
// listener registered after it.
static void remove_later(guint key) {
  g_idle_add_full(G_PRIORITY_HIGH, remove_now, GUINT_TO_POINTER(key), nullptr);
}

void atk_key_listener_guard_install(void) {
  if (real_remove_key_event_listener != nullptr) return;
  AtkUtilClass* util = ATK_UTIL_CLASS(g_type_class_ref(ATK_TYPE_UTIL));
  if (util->remove_key_event_listener == nullptr) return;
  real_remove_key_event_listener = util->remove_key_event_listener;
  util->remove_key_event_listener = remove_later;
}
