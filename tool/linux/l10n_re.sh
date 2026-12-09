# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# Sourced by wl_scenario.sh, wl_gates.sh and wl_gates_lib.sh (and the tests of their functions).
L10N_NEEDLE_PY="${L10N_NEEDLE_PY:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/l10n_needle.py}"
export L10N_NEEDLE_PY
# purpose: Every UI label the scenario looks for comes from the app's arb files (lib/l10n/intl_en.arb, intl_ru.arb) through
#   l10n_needle.py, never from a typed literal: when the app's text changes (or a screen gets localised) the needle follows.
#   input: l10n_needle.py's arguments ([--start] [--end word|eol|dollar] [--suffix S] [--first-sentence] KEY...).
#   output: an ERE/Python regex of the text of each key in en and ru (lower case; the match ignores case). A key the arb
#   files lack makes the helper exit 2 naming it on stderr; the regex is then a marker no screen text contains
#   (never an empty needle, which would match everything), so the step fails with the marker in its message.
#   Cost: a needle is built once per argument list and arb content, then read from a cache file: scenario wait loops ask for
#   the same needles on every poll, and a python start per needle per poll (~0.15 s under load) slowed every wait. The cache
#   directory is named by the content of the arb files and the helper, so an edited arb never serves an old needle; a
#   failed build is never cached.
if [ -z "${L10N_CACHE_DIR:-}" ]; then
  _l10n_root="$(cd "$(dirname "$L10N_NEEDLE_PY")/../.." && pwd)"
  L10N_CACHE_DIR="${TMPDIR:-/tmp}/bc-l10n-$(id -u)-$(cat "$_l10n_root/lib/l10n/intl_en.arb" "$_l10n_root/lib/l10n/intl_ru.arb" "$L10N_NEEDLE_PY" "$_l10n_root/tool/scenario/l10n_core.py" 2>/dev/null | sha1sum | cut -c1-16)"
  unset _l10n_root
fi
export L10N_CACHE_DIR
l10n_re() {
  local f v
  if mkdir -p -m 700 "$L10N_CACHE_DIR" 2>/dev/null && [ -O "$L10N_CACHE_DIR" ]; then
    f="$L10N_CACHE_DIR/$(printf '%s\0' "$@" | sha1sum | cut -c1-40)"
    if [ -s "$f" ]; then printf '%s' "$(<"$f")"; return 0; fi
  fi
  if v="$(python3 "$L10N_NEEDLE_PY" "$@")" && [ -n "$v" ]; then
    [ -n "$f" ] && printf '%s' "$v" >"$f.$$" && mv -f "$f.$$" "$f"
    printf '%s' "$v"
  else
    printf 'L10N-NEEDLE-FAILED:%s' "$*"
  fi
}
# purpose: The sign-in form (no chat list yet): its app-bar title and username field label (l10n loginAppBarTitle,
#   loginUsernameFieldLabel, en and ru). An ERE, no anchor.
login_form_re() { l10n_re loginAppBarTitle loginUsernameFieldLabel; }
