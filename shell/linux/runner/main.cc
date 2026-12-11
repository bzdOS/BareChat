// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_SHELL_RUNNER_MAIN
/// purpose: Process entrypoint of the shell: builds the MyApplication and
///   hands control to GTK.
/// intent: The shell starts the shared client; it contains no client logic.
// END_SHELL_RUNNER_MAIN
#include "my_application.h"

int main(int argc, char** argv) {
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
