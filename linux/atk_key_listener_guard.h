// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
#ifndef ATK_KEY_LISTENER_GUARD_H_
#define ATK_KEY_LISTENER_GUARD_H_

// START_ATK_KEY_LISTENER_GUARD_API
// purpose: Keep GTK's key-listener walk safe from a listener that unregisters
//   itself (or another) while the walk is running.
// intent: GTK 3 calls every ATK key listener in a plain loop over a static
//   list on each key press (_gtk_accessibility_key_snooper). The AT-SPI bridge
//   listener makes a synchronous D-Bus call and spins a nested main loop on
//   its private context; a client disconnect handled there removes the
//   bridge's key listener, which frees the very list node the GTK loop stands
//   on: the loop then reads freed memory and the app dies with SIGSEGV in
//   gtk_main_do_event while the user types.
// contract: call once after GTK has initialised (after the GtkApplication
//   startup chain-up). From then on atk_remove_key_event_listener only queues
//   the removal; it runs from an idle source on the default main context,
//   i.e. outside any key-listener walk. Repeated calls are no-ops.
// END_ATK_KEY_LISTENER_GUARD_API
void atk_key_listener_guard_install(void);

#endif  // ATK_KEY_LISTENER_GUARD_H_
