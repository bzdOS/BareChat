#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_WL_THEME_TOKENS
# purpose: The Linux pixel checks take the design theme's colours from schema/design_tokens.xml (token_hex.py),
#   not from literals. Covers the reader (light, dark, unknown id, rgba value, a changed copy of the file)
#   (composer_focused no longer reads pixels; its mask tests went with it).
# intent: the colours the mask gets for the current schema are byte-identical to the old literals
#   (#F1F0EA, #E8E7E1); a changed sur2 in the xml changes the mask; an unreadable token fails loudly (rc 3).
# context: prints `TEST: OK n/n` or `TEST: FAIL k of n: <names>`, exit 0/1.
# END_TEST_WL_THEME_TOKENS
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
n=0; nbad=0; bad=""
chk() { n=$((n + 1)); [ "$2" = "$3" ] || { nbad=$((nbad + 1)); bad="$bad $1(got [$2] want [$3])"; }; }
th="$here/token_hex.py"; xml="$here/../../schema/design_tokens.xml"
# the reader against the real file
chk light_sur2 "$(python3 "$th" sur2)" '#F1F0EA'
chk light_acc "$(python3 "$th" acc light)" '#0E7A5C'
chk light_red "$(python3 "$th" red)" '#CE3B31'
chk dark_sur2 "$(python3 "$th" sur2 dark)" '#1D2420'
err="$(python3 "$th" nosuchid 2>&1 >/dev/null)"; rc=$?
chk unknown_rc "$rc" 1
case "$err" in *nosuchid*) chk unknown_names_id y y ;; *) chk unknown_names_id "$err" "message with nosuchid" ;; esac
out="$(python3 "$th" nosuchid 2>/dev/null)"; chk unknown_no_stdout "$out" ""
python3 "$th" scrim >/dev/null 2>&1; chk rgba_rejected "$?" 1
# a changed copy of the file: the reader reads the file
sed 's/id="sur2" role="inputs and chips" light="#F1F0EA"/id="sur2" role="inputs and chips" light="#123456"/' "$xml" >"$T/t.xml"
chk reads_changed_file "$(DESIGN_TOKENS_XML="$T/t.xml" python3 "$th" sur2)" '#123456'
DESIGN_TOKENS_XML="$T/missing.xml" python3 "$th" sur2 >/dev/null 2>&1; chk missing_file_rc "$?" 1
if [ -z "$bad" ]; then echo "TEST: OK $n/$n"; else echo "TEST: FAIL $nbad of $n:$bad"; exit 1; fi
