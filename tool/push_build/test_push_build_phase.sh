#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_PHASE_TEST
# purpose: Check what push_build.sh does to one tip with stubbed builds: the build phase and its
#   checks, the same gate on a reused build, the publish step and the journal columns.
# intent: Covers: the tree is prepared first; schema and lint checks are red on drift and SKIP when
#   absent; a reused build passes the same gate, drops its fixtures and resets a forced screen, and
#   builds when the source is gone; only an OK master tip is published; step= and delays=.
# context: Usage: tool/push_build/test_push_build_phase.sh [script]   (defaults to the
#   push_build.sh next to this file; a falsification passes a mutated copy). One summary line.
#   Shared setup: tick_test_lib.sh.
# END_PUSH_BUILD_PHASE_TEST
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/tick_test_lib.sh"

# ---- the build phase prepares the tree (flutter gen-l10n) before anything else ----
FB="$T/fakebin"; mkdir -p "$FB"
printf '#!/bin/sh\n[ "$1" = gen-l10n ] || exit 3\n[ "${FAKE_FLUTTER_RC:-0}" = 0 ] || exit "$FAKE_FLUTTER_RC"\nmkdir -p lib/l10n && echo gen > lib/l10n/l10n.dart\n' > "$FB/flutter"; chmod +x "$FB/flutter"
PT="$T/preptree"; mkdir -p "$PT/scripts"; cp "$HERE/../../scripts/prepare_tree.sh" "$PT/scripts/prepare_tree.sh"; : > "$PT/l10n.yaml"
mkdir -p "$T/pbdir"
phase() { env PB_BUILD_TREE="$PT" PB_EXTRA_PATH="$FB" ANDROID_HOME=x FLUTTER_ROOT=x PB_SELF_COPY=1 "$@" bash "$SCRIPT" --phase-build deadbeef task/x "$T/pbdir"; }
chk "phase-build: no l10n before" "$(ls "$PT/lib/l10n" 2>/dev/null | wc -l)" 0
phase > /dev/null 2>&1
chk "phase-build: lib/l10n generated" "$(ls "$PT/lib/l10n/l10n.dart" 2>/dev/null | wc -l)" 1
rm -rf "$PT/lib"
out="$(phase FAKE_FLUTTER_RC=5 2>&1)"; rc=$?
chk "phase-build: generator failure is a failure" "$rc" 99
case "$out" in *"STAGE prepare FAIL"*) ;; *) chk "phase-build: failure is named" no yes;; esac

# ---- schema checks in the build phase: one summary line each; drift or bad XML is red ----
cat > "$PT/scripts/check_schema_gen.py" <<'EOF'
import os, sys
if os.environ.get("SCHEMA_GEN_BAD") == "1":
    print("schema-gen: FAIL keys.g.dart differs"); sys.exit(1)
print("schema-gen: OK"); sys.exit(0)
EOF
cat > "$PT/scripts/check_schema_xsd.py" <<'EOF'
import os, sys
if os.environ.get("SCHEMA_XSD_BAD") == "1":
    print("schema: FAIL element widget: invalid"); sys.exit(1)
print("schema: OK barechat.xml"); sys.exit(0)
EOF
out="$(phase 2>&1)"; rc=$?
chk "schema: gen step runs and reports one line" "$(printf '%s\n' "$out" | grep -c '^STAGE schema-gen OK: schema-gen: OK$')" 1
chk "schema: xsd step runs and reports one line" "$(printf '%s\n' "$out" | grep -c '^STAGE schema-xsd OK: schema: OK barechat.xml$')" 1
out="$(phase SCHEMA_GEN_BAD=1 2>&1)"; rc=$?
chk "schema: generated drift is red" "$rc" 89
chk "schema: drift line carries the reason" "$(printf '%s\n' "$out" | grep -c '^STAGE schema-gen FAIL: schema-gen: FAIL keys.g.dart differs$')" 1
out="$(phase SCHEMA_XSD_BAD=1 2>&1)"; rc=$?
chk "schema: invalid XML is red" "$rc" 89
chk "schema: bad XML line carries the reason" "$(printf '%s\n' "$out" | grep -c '^STAGE schema-xsd FAIL: schema: FAIL element widget: invalid$')" 1
rm -f "$PT/scripts/check_schema_xsd.py"
out="$(phase 2>&1)"; rc=$?
chk "schema: a tree without the xsd checker is a skip, not red" "$(printf '%s\n' "$out" | grep -c '^STAGE schema-xsd SKIP')" 1
chk "schema: skip does not fail the phase for that reason" "$rc" 91

# ---- lint guards in the same gate: lint-selectors and lint-ui-logic ----
mkdir -p "$PT/tool"
rm -f "$PT/scripts/check_schema_gen.py" "$PT/scripts/check_schema_xsd.py"
lintstub() { # path name
  cat > "$1" <<EOF2
import os, sys
rc = int(os.environ.get("$2_RC", "0"))
print("$2 first line"); print("$2 last line rc=%d" % rc); sys.exit(rc)
EOF2
}
lintstub "$PT/tool/check_selectors.py" SEL
lintstub "$PT/scripts/check_ui_logic.py" UIL
lintstub "$PT/scripts/check_route_reachability.py" RR
out="$(phase 2>&1)"; rc=$?
chk "lints: route-reach OK line" "$(printf '%s\n' "$out" | grep -c '^STAGE route-reach OK: RR last line rc=0$')" 1
out="$(phase RR_RC=1 2>&1)"; rc=$?
chk "lints: route-reach rc 1 is red" "$rc" 89
chk "lints: route-reach FAIL line names the check" "$(printf '%s\n' "$out" | grep -c '^STAGE route-reach FAIL: RR last line rc=1$')" 1
out="$(phase 2>&1)"; rc=$?
chk "lints: selectors OK line" "$(printf '%s\n' "$out" | grep -c '^STAGE lint-selectors OK: SEL last line rc=0$')" 1
chk "lints: ui-logic OK line" "$(printf '%s\n' "$out" | grep -c '^STAGE lint-ui-logic OK: UIL last line rc=0$')" 1
chk "lints: both OK does not fail the gate" "$rc" 91
out="$(phase SEL_RC=1 2>&1)"; rc=$?
chk "lints: selectors rc 1 is red" "$rc" 89
chk "lints: selectors FAIL line names the lint and its last line" "$(printf '%s\n' "$out" | grep -c '^STAGE lint-selectors FAIL: SEL last line rc=1$')" 1
out="$(phase UIL_RC=2 2>&1)"; rc=$?
chk "lints: ui-logic rc 2 is red" "$rc" 89
chk "lints: ui-logic rc 2 is FAIL not SKIP" "$(printf '%s\n' "$out" | grep -c '^STAGE lint-ui-logic FAIL: UIL last line rc=2$')" 1
chk "lints: ui-logic rc 2 is not a skip" "$(printf '%s\n' "$out" | grep -c 'lint-ui-logic SKIP')" 0
rm -f "$PT/tool/check_selectors.py" "$PT/scripts/check_ui_logic.py" "$PT/scripts/check_route_reachability.py"
out="$(phase 2>&1)"; rc=$?
chk "lints: absent selectors is SKIP" "$(printf '%s\n' "$out" | grep -c '^STAGE lint-selectors SKIP')" 1
chk "lints: absent ui-logic is SKIP" "$(printf '%s\n' "$out" | grep -c '^STAGE lint-ui-logic SKIP')" 1
chk "lints: skips do not fail the gate" "$rc" 91

# ---- the REUSE_android branch runs the same early gate before it copies the APKs ----
# A tool/-only change skips phase_build (and its schema_checks) and goes straight to reuse +
# scenario, so the gate must run on this tree here too. REUSE_android is only reached through a
# real tick (pipeline() runs inside process()), so this section runs full ticks with the reuse
# preconditions set up directly: built.android on an older tip, its APK directory, and a
# tool/-only commit between the two. The slot build and the scenario are stubbed.
C5="$T/c5.git"; W5="$T/w5"; S5D="$T/c5state"; WT5="$T/wt5"
git -c init.defaultBranch=master init -q --bare "$C5"; git init -q "$W5"
g5() { git -C "$W5" -c user.email=t@t -c user.name=t "$@"; }
mkdir -p "$W5/scripts" "$W5/tool"
printf '#!/bin/sh\nexit 0\n' > "$W5/scripts/prepare_tree.sh"
g5 add -A; g5 commit -q -m base; g5 push -q "$C5" HEAD:refs/heads/master   # WT5 is made by prepare_tree
run5() { env -u PB_PIPELINE_CMD PB_CANON="$C5" PB_STATE="$S5D" PB_BUILD_TREE="$WT5" \
  PB_DEVICE=x PB_DEVICE_LOCK="$T/dev5.lock" PB_HOMESERVER=http://127.0.0.1:8448 PB_CONSOLE_BIN="$T/console5" \
  PB_SLOT_NAME=test5 ANDROID_HOME=x FLUTTER_ROOT=x PB_REQUIRED_PLATFORMS=android \
  PB_ANDROID_BUILD_CMD="$T/slotbuild5.sh" PB_SCENARIO_CMD="$T/scn5.sh" PB_ADB="$T/adb5.sh" "$@" bash "$SCRIPT"; }
: > "$T/dev5.lock"; printf '#!/bin/sh\nexit 0\n' > "$T/console5"; chmod +x "$T/console5"
printf '#!/bin/sh\necho "SLOT BUILD CALLED"\nexit 0\n' > "$T/slotbuild5.sh"; chmod +x "$T/slotbuild5.sh"
# the scenario stub leaves two pushed fixtures, as media_fixtures.py does under <run dir>/scn/run-*/media-fixtures
printf '#!/bin/sh\necho "PHASE_SCENARIO CALLED"\nmkdir -p "$1/scn/run-1/media-fixtures"\n: > "$1/scn/run-1/media-fixtures/send-1-media-large.bin"\n: > "$1/scn/run-1/media-fixtures/send-1-отчёт тест.pdf"\nexit 0\n' > "$T/scn5.sh"; chmod +x "$T/scn5.sh"
# the adb stub logs its arguments; with $T/adb5.forced present its screen is forced (as the stand was on 13.12)
# until `wm size reset` / `wm density reset`
cat > "$T/adb5.sh" <<EOS
#!/bin/sh
printf '%s\\n' "\$@" >> "$T/adb5.log"
case "\$*" in
  *"shell wm size reset") rm -f "$T/adb5.forced" ;;
  *"shell wm density reset") rm -f "$T/adb5.forced.d" ;;
  *"shell wm size") echo "Physical size: 400x898"; [ -e "$T/adb5.forced" ] && echo "Override size: 1280x800" ;;
  *"shell wm density") echo "Physical density: 156"; [ -e "$T/adb5.forced.d" ] && echo "Override density: 160" ;;
esac
exit 0
EOS
chmod +x "$T/adb5.sh"
run5   # baseline: the tip is recorded, nothing is built
B5="$(git -C "$C5" rev-parse refs/heads/master)"
P5="$S5D/built-pkg/android/${B5:0:12}"   # the kept package of the last real build
printf '%s\n' "$B5" > "$S5D/built.android"; mkdir -p "$P5"
printf 'apk\n' > "$P5/app-x86_64-release.apk"; printf 'apk\n' > "$P5/app-arm64-v8a-release.apk"
printf 'import sys\nprint("SEL last line rc=0")\nsys.exit(0)\n' > "$W5/tool/check_selectors.py"
g5 add -A; g5 commit -q -m toolchange; g5 push -q "$C5" HEAD:refs/heads/master   # tool/-only: reuse applies
run5
R5="$S5D/run-$(git -C "$C5" rev-parse refs/heads/master | cut -c1-12)/run.log"
chk "reuse gate: the reuse path is the one taken" "$(grep -c '^STAGE android REUSED build' "$R5")" 1
chk "reuse gate: green lint is OK" "$(grep -c '^STAGE lint-selectors OK' "$R5")" 1
chk "reuse gate: green lint line comes before the REUSED line" \
  "$(awk '/^STAGE lint-selectors OK/{a=NR} /^STAGE android REUSED build/{b=NR} END{print (a && b && a < b) ? "yes" : "no"}' "$R5")" yes
chk "reuse gate: green lint reaches the scenario" "$(grep -c 'PHASE_SCENARIO CALLED' "$R5")" 1
chk "reuse gate: green lint does not rebuild" "$(grep -c 'SLOT BUILD CALLED' "$R5")" 0
# the scenario's fixtures leave the device's Download after the run, by exact name (12.12: 5 GB of past large files)
chk "fixtures drop: one rm on the device" "$(grep -c '^rm$' "$T/adb5.log" 2>/dev/null)" 1
chk "fixtures drop: the device is the run's" "$(grep -B3 '^rm$' "$T/adb5.log" | head -2 | tr '\n' ' ')" "-s x "
chk "display: an unforced screen is left alone" "$(grep -c '^reset$' "$T/adb5.log")" 0
chk "display: and the run says nothing about it" "$(grep -c '^STAGE scenario display set' "$R5")" 0
chk "fixtures drop: exactly the pushed names, quoted" "$(grep -c "^'/sdcard/Download/send-1-media-large.bin'$\|^'/sdcard/Download/send-1-отчёт тест.pdf'$" "$T/adb5.log")" 2
chk "fixtures drop: nothing else is removed" "$(grep -c '^./sdcard/' "$T/adb5.log")" 2
chk "fixtures drop: the run says so" "$(grep -c '^STAGE scenario fixtures dropped 2 from /sdcard/Download (rc 0)$' "$R5")" 1
# a screen forced from outside the run goes back to the device's own before the scenario (13.12: 1280x800 left
# on the stand hid Delete below the message menu's visible part, delete_message_both_sides red on every run)
: > "$T/adb5.log"; : > "$T/adb5.forced"; : > "$T/adb5.forced.d"
printf '%s\n' "$B5" > "$S5D/built.android"
printf 'import sys\nprint("SEL last line rc=0")\nsys.exit(0)\n' > "$W5/tool/check_selectors.py"; echo 1 > "$W5/tool/forced"
g5 add -A; g5 commit -q -m forced; g5 push -q "$C5" HEAD:refs/heads/master
run5
R5="$S5D/run-$(git -C "$C5" rev-parse refs/heads/master | cut -c1-12)/run.log"
chk "display: the forced size is reset before the scenario" "$(awk '/^reset$/{r=NR} END{print r?"y":"n"}' "$T/adb5.log"):$([ -e "$T/adb5.forced" ] && echo n || echo y)" y:y
chk "display: the forced density is reset too" "$([ -e "$T/adb5.forced.d" ] && echo n || echo y)" y
chk "display: the run names what was forced and what it is now" "$(grep -c '^STAGE scenario display set: size 1280x800 -> 400x898, density 160 -> 156$' "$R5")" 1
chk "display: the reset comes before the scenario" "$(awk '/^STAGE scenario display set/{a=NR} /PHASE_SCENARIO CALLED/{b=NR} END{print (a && b && a < b) ? "y" : "n"}' "$R5")" y
# a tag (release) run builds, whatever tool/-only says: the kept package may carry this machine's path
: > "$T/adb5.log"
printf '%s\n' "$B5" > "$S5D/built.android"; echo 2 > "$W5/tool/forced"
g5 add -A; g5 commit -q -m tagtool; g5 push -q "$C5" HEAD:refs/heads/master
run5 PB_MODE=tag
R5="$S5D/run-$(git -C "$C5" rev-parse refs/heads/master | cut -c1-12)/run.log"
chk "tag run: no reuse of the kept package" "$(grep -c '^STAGE android REUSED build' "$R5")" 0
chk "tag run: it builds" "$(grep -c 'SLOT BUILD CALLED' "$R5")" 1
printf '%s\n' "$B5" > "$S5D/built.android"   # the stub build left no package: the kept one is the source again
# the reuse source disappears after the run was planned (13.12: a concurrent run's PRUNE removed it and
# the master run copied no APK): the run builds instead of running the scenario on a missing APK.
# The tree's own selectors lint runs inside the reuse branch before the copy, so it removes the source.
printf 'import shutil, sys\nshutil.rmtree("%s", ignore_errors=True)\nprint("SEL last line rc=0")\nsys.exit(0)\n' "$P5" > "$W5/tool/check_selectors.py"
printf '#!/bin/sh\necho "SLOT BUILD CALLED"\nprintf apk > "$3/app-x86_64-release.apk"; printf apk > "$3/app-arm64-v8a-release.apk"\nexit 0\n' > "$T/slotbuild5b.sh"; chmod +x "$T/slotbuild5b.sh"
g5 add -A; g5 commit -q -m toolgone; g5 push -q "$C5" HEAD:refs/heads/master
run5 PB_ANDROID_BUILD_CMD="$T/slotbuild5b.sh"
R5="$S5D/run-$(git -C "$C5" rev-parse refs/heads/master | cut -c1-12)/run.log"
chk "reuse gone: the run says the source is gone" "$(grep -c '^STAGE android reuse source of .* is gone: building$' "$R5")" 1
chk "reuse gone: no REUSED line" "$(grep -c '^STAGE android REUSED build' "$R5")" 0
chk "reuse gone: the run builds" "$(grep -c 'SLOT BUILD CALLED' "$R5")" 1
chk "reuse gone: the built APK reaches the scenario" "$(grep -c 'PHASE_SCENARIO CALLED' "$R5")" 1
chk "reuse gone: the verdict does not claim a reused build" "$(grep '^ANDROID ' "$S5D/run-$(git -C "$C5" rev-parse refs/heads/master | cut -c1-12)/verdict3" 2>/dev/null | grep -c 'build=reused')" 0
printf 'import sys\nprint("SEL last line rc=1")\nsys.exit(1)\n' > "$W5/tool/check_selectors.py"
g5 add -A; g5 commit -q -m toolred; g5 push -q "$C5" HEAD:refs/heads/master
run5
R5="$S5D/run-$(git -C "$C5" rev-parse refs/heads/master | cut -c1-12)/run.log"
chk "reuse gate: red lint names the stage" "$(grep -c '^STAGE lint-selectors FAIL: SEL last line rc=1$' "$R5")" 1
chk "reuse gate: red lint never reaches the scenario" "$(grep -c 'PHASE_SCENARIO CALLED' "$R5")" 0
chk "reuse gate: red lint copies no APK" "$(ls "$S5D/run-$(git -C "$C5" rev-parse refs/heads/master | cut -c1-12)"/app-*-release.apk 2>/dev/null | wc -l)" 0
chk "reuse gate: red lint is the failed step of the run" "$(awk -F'\t' '$4=="FAIL"{print $8}' "$S5D/journal.tsv" | tail -1 | grep -c 'lint-selectors')" 1

# ---- publish step: the master tip's Android build into PB_PUBLISH_ROOT ----
C3="$T/c3.git"; W3="$T/w3"; S3D="$T/c3state"; PUB="$T/pub"; L3="$S3D/tick.log"; J3="$S3D/journal.tsv"
git -c init.defaultBranch=master init -q --bare "$C3"; git init -q "$W3"
g3() { git -C "$W3" -c user.email=t@t -c user.name=t "$@"; }
printf '#!/bin/sh\necho "$1 $2" >> "%s/runs3"\necho "apk-of-$1" > "$3/app-x86_64-release.apk"\necho "${PB_MODE:-check}" > "$3/app-x86_64-release.apk.mode"\nexit ${STUB_RC3:-0}\n' "$T" > "$T/pipe3.sh"; chmod +x "$T/pipe3.sh"
run3() { env PB_MODE=tag PB_CANON="$C3" PB_STATE="$S3D" PB_BUILD_TREE="$T/wt3" PB_PIPELINE_CMD="$T/pipe3.sh" "$@" bash "$SCRIPT"; }
pub_n() { ls -d "$PUB"/android-* 2>/dev/null | wc -l; }
runs3() { [ -f "$T/runs3" ] && wc -l < "$T/runs3" || echo 0; }
mkdir -p "$PUB"
g3 commit -q --allow-empty -m base; g3 push -q "$C3" HEAD:refs/heads/master; g3 push -q "$C3" HEAD:refs/heads/task/old
run3   # baseline
# master tip built and OK; the variable is unset: off, nothing put out
g3 commit -q --allow-empty -m pm1; PM1="$(g3 rev-parse HEAD)"; g3 push -q "$C3" HEAD:refs/heads/master
run3
chk "publish: unset variable -> off line" "$(grep -c 'publish: off' "$L3")" 1
chk "publish: unset variable -> nothing put out" "$(pub_n)" 0
# the variable is set: OK under a foreign branch name, its directory holds the APK of that sha
run3 PB_PUBLISH_ROOT="$PUB"
chk "publish: OK under another name -> directory put out" "$([ -d "$PUB/android-${PM1:0:8}-release" ] && echo yes || echo no)" yes
chk "publish: the APK is the one of that sha" "$(cat "$PUB/android-${PM1:0:8}-release/app-x86_64-release.apk" 2>/dev/null)" "apk-of-$PM1"
chk "publish: BASE.txt has the full sha" "$(cat "$PUB/android-${PM1:0:8}-release/BASE.txt" 2>/dev/null)" "$PM1"
chk "publish: no temporary directory left" "$(ls -A "$PUB" | grep -c '^\.publish\.')" 0
chk "publish: no extra build was needed" "$(runs3)" 1
# already put out: nothing
before="$(runs3)"; run3 PB_PUBLISH_ROOT="$PUB"
chk "publish: already there -> still one directory" "$(pub_n)" 1
chk "publish: already there -> no build" "$(( $(runs3) - before ))" 0
chk "publish: already there -> line" "$(grep -c 'already there' "$L3")" 1
# a tip whose build FAILs is not an OK (its directory even holds an APK): nothing put out, the reason is a line
g3 commit -q --allow-empty -m pm2; PM2="$(g3 rev-parse HEAD)"; g3 push -q "$C3" HEAD:refs/heads/master
before="$(runs3)"; run3 PB_PUBLISH_ROOT="$PUB" STUB_RC3=1
chk "publish: FAIL is in the journal" "$(awk -F'\t' -v s="$PM2" '$2==s && $4=="FAIL"' "$J3" | wc -l)" 1
chk "publish: no OK -> nothing put out" "$(pub_n)" 1
chk "publish: no OK -> reason line" "$(grep -c "no OK for master ${PM2:0:12}" "$L3")" 1
# the next tick: the sha has its verdict, so it is neither built again nor queued by the publish step
before="$(runs3)"; run3 PB_PUBLISH_ROOT="$PUB"
chk "publish: no OK -> no build queued" "$(( $(runs3) - before ))" 0
chk "publish: FAIL only -> nothing put out" "$(pub_n)" 1
chk "publish: FAIL only -> no build queued" "$(( $(runs3) - before ))" 0
# legacy journal lines from the time branches were built: OK for the new tip under a foreign branch name,
# whose directory holds another sha's APK, and no run of its own as master. The APK left is not the tip's.
g3 commit -q --allow-empty -m pm2b; PM2B="$(g3 rev-parse HEAD)"; g3 push -q "$C3" HEAD:refs/heads/master
g3 commit -q --allow-empty -m other; PX="$(g3 rev-parse HEAD)"
printf '2026-01-01T00:00:00Z\t%s\ttask/feat-b\tOK\t1\ttk\trc=0\n2026-01-02T00:00:00Z\t%s\ttask/feat-b\tOK\t1\ttk\trc=0\n' "$PM2B" "$PX" >> "$J3"
mkdir -p "$S3D/task_feat-b"; echo "apk-of-$PX" > "$S3D/task_feat-b/app-x86_64-release.apk"
n0="$(wc -l < "$J3")"; t0="$(wc -l < "$L3")"; r0="$(runs3)"
env PB_CANON="$C3" PB_STATE="$S3D" PB_PUBLISH_ROOT="$PUB" bash "$SCRIPT" --publish-dry-run > "$T/dry3.out" 2>&1; chk "publish: dry-run rc" "$?" 0
chk "publish: dry-run says it would queue" "$(grep -c "^publish: would queue ${PM2B:0:12} for a build as branch master" "$T/dry3.out")" 1
chk "publish: dry-run writes no journal line" "$(wc -l < "$J3")" "$n0"
chk "publish: dry-run writes no log line" "$(wc -l < "$L3")" "$t0"
chk "publish: dry-run builds nothing" "$(runs3)" "$r0"
chk "publish: dry-run puts nothing out" "$(pub_n)" 1
# the real tick: the tip is built as master (the tick does it, the publish step would otherwise) and put out
run3 PB_PUBLISH_ROOT="$PUB"
chk "publish: tip built as branch master" "$(tail -1 "$T/runs3")" "$PM2B master"
chk "publish: master run has its own journal line" "$(awk -F'\t' -v s="$PM2B" '$2==s && $3=="master" && $4=="OK"' "$J3" | wc -l)" 1
chk "publish: queued build is put out" "$(cat "$PUB/android-${PM2B:0:8}-release/app-x86_64-release.apk" 2>/dev/null)" "apk-of-$PM2B"
chk "publish: the other sha's APK was not taken" "$(grep -c "apk-of-$PX" "$PUB"/android-*/app-x86_64-release.apk | grep -vc ':0$')" 0
chk "publish: nothing was deleted" "$(pub_n)" 2
# dry-run when the master directory holds the APK: names the source and writes nothing
g3 commit -q --allow-empty -m pm3; PM3="$(g3 rev-parse HEAD)"; g3 push -q "$C3" HEAD:refs/heads/master; run3
t0="$(wc -l < "$L3")"
env PB_CANON="$C3" PB_STATE="$S3D" PB_PUBLISH_ROOT="$PUB" bash "$SCRIPT" --publish-dry-run > "$T/dry3.out" 2>&1
chk "publish: dry-run names the directory it would put out" "$(grep -c "^publish: would put out android-${PM3:0:8}-release from .*/master/app-x86_64-release.apk" "$T/dry3.out")" 1
chk "publish: dry-run with a source puts nothing out" "$(pub_n)" 2
chk "publish: dry-run with a source writes no log line" "$(wc -l < "$L3")" "$t0"
chk "publish: dry-run without the variable says off" "$(env PB_CANON="$C3" PB_STATE="$S3D" bash "$SCRIPT" --publish-dry-run 2>&1)" "publish: off"

# ---- journal columns step= and delays= (a failed step, DELAY lines of the scenario log) ----
C4="$T/c4.git"; W4="$T/w4"; S4D="$T/c4state"; J4="$S4D/journal.tsv"
git -c init.defaultBranch=master init -q --bare "$C4"; git init -q "$W4"
g4() { git -C "$W4" -c user.email=t@t -c user.name=t "$@"; }
printf '#!/bin/sh\necho "$1 $2" >> "%s/runs4"\necho "apk-of-$1" > "$3/app-x86_64-release.apk"\necho tag > "$3/app-x86_64-release.apk.mode"\n[ -f "%s/scn4.log" ] && cp "%s/scn4.log" "$3/scenario.log"\n[ -f "%s/stage4" ] && cat "%s/stage4"\nexit ${STUB_RC4:-0}\n' "$T" "$T" "$T" "$T" "$T" > "$T/pipe4.sh"; chmod +x "$T/pipe4.sh"
run4() { env PB_CANON="$C4" PB_STATE="$S4D" PB_BUILD_TREE="$T/wt4" PB_PIPELINE_CMD="$T/pipe4.sh" "$@" bash "$SCRIPT"; }
runs4() { [ -f "$T/runs4" ] && wc -l < "$T/runs4" || echo 0; }
g4 commit -q --allow-empty -m base; g4 push -q "$C4" HEAD:refs/heads/master; g4 push -q "$C4" HEAD:refs/heads/task/old
run4   # baseline
# OK without any DELAY line
g4 commit -q --allow-empty -m ok1; K1="$(g4 rev-parse HEAD)"; g4 push -q "$C4" "$K1:refs/heads/master"; run4
chk "journal: OK without DELAY has 9 columns" "$(awk -F'\t' -v s="$K1" '$2==s {print NF}' "$J4")" 10
chk "journal: OK without DELAY is step=- delays=-" "$(awk -F'\t' -v s="$K1" '$2==s {print $8 " " $9}' "$J4")" "step=- delays=-"
# FAIL with a named step and DELAY lines
printf 'OK a_step\nDELAY a_step 120 500\nDELAY send_message 900 500\nFAIL send_message no echo\nSCENARIO: FAIL steps=1/3 mode=release apk=x failed=send_message\n' > "$T/scn4.log"
g4 commit -q --allow-empty -m fail1; K2="$(g4 rev-parse HEAD)"; g4 push -q "$C4" "$K2:refs/heads/master"; STUB_RC4=1 run4
chk "journal: FAIL verdict" "$(awk -F'\t' -v s="$K2" '$2==s {print $4}' "$J4")" FAIL
chk "journal: FAIL has the failed step" "$(awk -F'\t' -v s="$K2" '$2==s {print $8}' "$J4")" "step=send_message"
chk "journal: FAIL has the delays" "$(awk -F'\t' -v s="$K2" '$2==s {print $9}' "$J4")" "delays=a_step:120/500,send_message:900/500"
chk "journal: FAIL line has 9 columns" "$(awk -F'\t' -v s="$K2" '$2==s {print NF}' "$J4")" 10
# no failed= in the summary: the last FAIL step line is taken
printf 'DELAY s1 5 9\nFAIL s7 boom\nSCENARIO: FAIL steps=1/3\n' > "$T/scn4.log"
g4 commit -q --allow-empty -m fail2; K3="$(g4 rev-parse HEAD)"; g4 push -q "$C4" "$K3:refs/heads/master"; STUB_RC4=1 run4
chk "journal: step from the last FAIL line" "$(awk -F'\t' -v s="$K3" '$2==s {print $8}' "$J4")" "step=s7"
# a build stage failure without a scenario log: the failed STAGE
rm -f "$T/scn4.log"; printf 'STAGE cores FAIL\n' > "$T/stage4"
g4 commit -q --allow-empty -m fail3; K4="$(g4 rev-parse HEAD)"; g4 push -q "$C4" "$K4:refs/heads/master"; STUB_RC4=1 run4
chk "journal: step from a failed STAGE" "$(awk -F'\t' -v s="$K4" '$2==s {print $8 " " $9}' "$J4")" "step=cores delays=-"
rm -f "$T/stage4"
# OK with DELAY lines keeps them
printf 'DELAY s1 5 9\nSCENARIO: OK steps=1/1 mode=release apk=x\n' > "$T/scn4.log"
g4 commit -q --allow-empty -m ok2; K5="$(g4 rev-parse HEAD)"; g4 push -q "$C4" "$K5:refs/heads/master"; run4
chk "journal: OK with DELAY" "$(awk -F'\t' -v s="$K5" '$2==s {print $8 " " $9}' "$J4")" "step=- delays=s1:5/9"
# DELAY lines with extra trailing fields: the first four are read, the rest ignored; non-integer ms is dropped
printf 'DELAY s1 5 9 load=1.23\nDELAY s2 7 8 load=0.5 extra=x\nDELAY s3 1.5 9 load=1\nSCENARIO: OK steps=1/1 mode=release apk=x\n' > "$T/scn4.log"
g4 commit -q --allow-empty -m ok3; K6="$(g4 rev-parse HEAD)"; g4 push -q "$C4" "$K6:refs/heads/master"; run4
chk "journal: DELAY with extra fields" "$(awk -F'\t' -v s="$K6" '$2==s {print $9}' "$J4")" "delays=s1:5/9,s2:7/8"
rm -f "$T/scn4.log"
# mixed journal: an old 7-column OK line (branch name master) is read like the new ones by already_done, the APK choice and the OK check of the tip
g4 commit -q --allow-empty -m m7; M7="$(g4 rev-parse HEAD)"; g4 push -q "$C4" HEAD:refs/heads/master
mkdir -p "$S4D/master"; echo apk-old7 > "$S4D/master/app-x86_64-release.apk"; echo tag > "$S4D/master/app-x86_64-release.apk.mode"; echo "$M7" > "$S4D/master/SHA"   # the published copy names its sha (parallel dispatcher); an APK of another sha is never put out
printf '2026-01-01T00:00:00Z\t%s\tmaster\tOK\t1\ttk\trc=0\n' "$M7" >> "$J4"
n0="$(runs4)"; run4
chk "journal mixed: old line counts as done" "$(( $(runs4) - n0 ))" 0
PUB4="$T/pub4"; mkdir -p "$PUB4"
env PB_CANON="$C4" PB_STATE="$S4D" PB_PUBLISH_ROOT="$PUB4" bash "$SCRIPT" --publish-dry-run > "$T/dry4.out" 2>&1
chk "journal mixed: old OK line gives the APK" "$(grep -c "^publish: would put out android-${M7:0:8}-release from .*/master/app-x86_64-release.apk" "$T/dry4.out")" 1
g4 commit -q --allow-empty -m m9; M9="$(g4 rev-parse HEAD)"; g4 push -q "$C4" HEAD:refs/heads/master; run4
env PB_CANON="$C4" PB_STATE="$S4D" PB_PUBLISH_ROOT="$PUB4" bash "$SCRIPT" --publish-dry-run > "$T/dry4.out" 2>&1
chk "journal mixed: new OK line gives the APK" "$(grep -c "^publish: would put out android-${M9:0:8}-release from .*/master/app-x86_64-release.apk" "$T/dry4.out")" 1

# ---- single nesting: core target dir base is passed without /$t (build-core appends by-target/$t) ----
if grep -Fq 'BARECHAT_CORE_TARGET_DIR="$PB_CORE_TARGET_BASE/$t"' "$SCRIPT"; then
  chk "push_build: core target dir base without target suffix (no double by-target nesting)" bad ok
elif grep -Fq 'BARECHAT_CORE_TARGET_DIR="$PB_CORE_TARGET_BASE"' "$SCRIPT"; then
  chk "push_build: core target dir base without target suffix (no double by-target nesting)" ok ok
else
  chk "push_build: core target dir base without target suffix (no double by-target nesting)" missing ok
fi

finish test_push_build_phase
