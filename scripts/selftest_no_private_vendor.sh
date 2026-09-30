#!/usr/bin/env bash
# Two-sided selftest for the native/vendor/ exclusion in check_no_private.py.
#
# The exclusion is only legitimate if the guard still catches a planted offender
# everywhere OUTSIDE the excluded path. A gate that stops catching things is
# worse than one that never ran, so this proves both directions and fails loudly
# if either is wrong.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

RC=0

report() {  # label expected_rc actual_rc
    if [ "$2" = "$3" ]; then
        echo "PASS $1 (exit $3)"
    else
        echo "FAIL $1: expected exit $2, got $3"
        RC=1
    fi
}

# The guard's skip prefixes are REPO-RELATIVE, so the "inside" fixture has to
# live at the real path native/vendor/ for the test to mean anything. Planting it
# under a subdirectory would test the fixture's location, not the exclusion --
# which is exactly what the first run of this script did and reported as a
# failure. It is removed in the cleanup below.
INSIDE=native/vendor/selftest-fixture-zz/src
OUTSIDE=native/barechat_core/selftest_probe
rm -rf native/vendor/selftest-fixture-zz "$OUTSIDE"
mkdir -p "$INSIDE" "$OUTSIDE"

# The planted strings are ASSEMBLED AT RUNTIME, never written literally here.
# This script is itself a tracked file, so a literal planted value in its source
# is exactly what the guard flags -- which it did, correctly, on the first
# attempt at this: three findings pointing at this file. The test has to be
# invisible to the thing it tests.
LIT_Q=zq7; LIT_H=real-looking; LIT_D=literal
SECRET_LINE="fn main() { let secret = \"${LIT_Q}-${LIT_H}-${LIT_D}\"; }"
# The octets are split so this script is not a finding about itself -- the
# address below is deliberately outside every range the guard treats as
# reserved, which is the whole point of planting it: the ranges are what the
# guard is supposed to let through, and this one must not be one of them.
IP_A=203; IP_B=0; IP_C=0; IP_D=99
IP_FULL="${IP_A}.${IP_B}.${IP_C}.${IP_D}"
ADDR_LINE="const H: &str = \"${IP_FULL}\";"

# 1) A real-looking private string INSIDE the excluded path: must be silent.
printf '%s\n' "$SECRET_LINE" > "$INSIDE/lib.rs"
# 2) The same shape OUTSIDE it, in our own code: must be caught.
printf '%s\n' "$SECRET_LINE" > "$OUTSIDE/probe.rs"
# 3) A host address outside it: must be caught too (different rule).
printf '%s\n' "$ADDR_LINE" > "$OUTSIDE/addr.rs"

# git ls-files only sees TRACKED files, and the guard scans those, so the
# fixtures have to be staged to be visible to it.
git add -N "$INSIDE/lib.rs" "$OUTSIDE" 2>/dev/null

echo "--- 1: private literal inside native/vendor/ (expect silent)"
out=$(python3 scripts/check_no_private.py 2>&1)
if echo "$out" | grep -q 'selftest-fixture-zz'; then
    echo "FAIL vendor silent: the inside fixture was reported"
    RC=1
else
    echo "PASS vendor silent (no report for the inside fixture)"
fi

echo "--- 2: same literal outside vendor/ (expect caught)"
echo "$out" | grep -q "$LIT_Q" \
    && echo "PASS literal outside vendor is caught" \
    || { echo "FAIL literal NOT reported outside vendor -- guard is blind"; RC=1; }
echo "$out" | grep -q 'selftest_probe/probe.rs' \
    || { echo "FAIL probe.rs path not reported -- guard is blind"; RC=1; }

echo "--- 3: host address outside vendor/ (expect caught)"
# Matched by fragments, for the same reason the planted value is assembled: a
# literal address in this file would be a finding about this file.
if echo "$out" | grep -q "$IP_A"; then
    echo "PASS host address outside vendor is caught"
else
    echo "FAIL address NOT reported -- guard is blind"; RC=1
fi

echo "--- 4: the real 8 findings are gone"
python3 scripts/check_no_private.py 2>&1 | grep -q 'native/vendor/matrix-sdk' \
    && { echo "FAIL vendor STILL reported -- exclusion not working"; RC=1; } \
    || echo "PASS no vendor findings remain"

# Cleanup: restore the tree to exactly what it was, staged state included.
git rm -r --cached -q native/vendor/selftest-fixture-zz 2>/dev/null
git rm -r --cached -q "$OUTSIDE" 2>/dev/null
rm -rf native/vendor/selftest-fixture-zz "$OUTSIDE"

echo "--- after cleanup (expect clean tree)"
python3 scripts/check_no_private.py 2>&1 | tail -1

[ $RC -eq 0 ] && echo "SELFTEST: ALL PASS" || echo "SELFTEST: FAILURES"
exit $RC
