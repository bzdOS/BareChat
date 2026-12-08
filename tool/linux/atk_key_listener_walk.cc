// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_ATK_KEY_LISTENER_WALK
// purpose: Drive GTK's real key-listener walk with a listener that
//   unregisters itself mid-walk, the way the AT-SPI bridge does when a client
//   disconnects during its nested D-Bus loop.
// input: argv[1] "guarded" (linux/atk_key_listener_guard.cc installed) or
//   "bare" (stock GTK behaviour).
// output: stdout "A=<calls> B=<calls>" after three key presses; exit 0.
//   In "bare" mode with freed memory filled (ASan free fill) the walk reads
//   the freed list node and the process dies with SIGSEGV.
// END_ATK_KEY_LISTENER_WALK
#include <gtk/gtk.h>
#include <atk/atk.h>
#include <stdio.h>
#include <string.h>

#include "atk_key_listener_guard.h"

static guint key_a = 0;
static int calls_a = 0;
static int calls_b = 0;

static gint listener_a(AtkKeyEventStruct* event, gpointer data) {
  calls_a++;
  atk_remove_key_event_listener(key_a);
  return FALSE;
}

static gint listener_b(AtkKeyEventStruct* event, gpointer data) {
  calls_b++;
  return FALSE;
}

static void press(GtkWidget* window) {
  GdkEvent* ev = gdk_event_new(GDK_KEY_PRESS);
  ev->key.window = GDK_WINDOW(g_object_ref(gtk_widget_get_window(window)));
  ev->key.keyval = GDK_KEY_a;
  ev->key.string = g_strdup("a");
  ev->key.length = 1;
  ev->key.time = GDK_CURRENT_TIME;
  GdkSeat* seat = gdk_display_get_default_seat(gdk_display_get_default());
  gdk_event_set_device(ev, gdk_seat_get_keyboard(seat));
  gtk_main_do_event(ev);
  gdk_event_free(ev);
  while (g_main_context_iteration(nullptr, FALSE)) {
  }
}

int main(int argc, char** argv) {
  const bool guarded = argc > 1 && strcmp(argv[1], "guarded") == 0;
  gtk_init(&argc, &argv);
  GtkWidget* window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  gtk_widget_show(window);
  if (guarded) atk_key_listener_guard_install();
  key_a = atk_add_key_event_listener(listener_a, nullptr);
  guint key_b = atk_add_key_event_listener(listener_b, nullptr);
  if (key_a == 0 || key_b == 0) {
    fprintf(stderr, "no ATK key listener support\n");
    return 2;
  }
  for (int i = 0; i < 3; i++) press(window);
  printf("A=%d B=%d\n", calls_a, calls_b);
  return 0;
}
