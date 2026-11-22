#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Launch the BareChat Linux bundle from a clean environment.
#
# The bundle carries every library it needs in lib/ -- tool/linux/build.sh
# stages the plugin libraries there and normalises every RUNPATH to $ORIGIN --
# so the dynamic linker already finds them without help. What a clean target
# may not have is the environment around the binary, and that is what this
# script provides:
#
#   * LD_LIBRARY_PATH, pointing at the bundle's own lib/. Belt-and-braces for
#     a target whose linker ignores $ORIGIN; harmless where it does not,
#     because the bundle's libraries are the same files either way.
#   * a writable HOME. The app keeps its config and store under $HOME (via
#     path_provider); a target with no HOME, or a read-only one, must not make
#     the app fail to start. When HOME is unset or unwritable we fall back to
#     a directory beside the bundle, which is writable by whoever can run it.
#
# The display is NOT set here: a GUI app needs one, but which (X11 or Wayland)
# is the desktop's business, not the bundle's. Run this under the session's
# DISPLAY / WAYLAND_DISPLAY and the app uses it.
#
#   ./barechat.sh            launch the app
#   ./barechat.sh --version  forward any flag to the binary
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# The bundle's own libraries first, so a target with none of them still finds
# them; anything already on LD_LIBRARY_PATH stays reachable behind them.
export LD_LIBRARY_PATH="$here/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

# A writable HOME, falling back to a directory beside the bundle. Only when the
# environment does not already provide one: an explicit HOME is the user's
# choice and is left exactly as it is.
if [ -z "${HOME:-}" ] || [ ! -w "${HOME:-/nonexistent}" ]; then
  HOME="$here/.home"
  export HOME
fi
mkdir -p "$HOME"

exec "$here/barechat" "$@"
