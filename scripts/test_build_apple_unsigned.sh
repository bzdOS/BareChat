#!/usr/bin/env bash
# Tests build-macos.sh and build-ios-unsigned.sh with stub flutter/codesign/ditto/zip.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
FAIL=0
ok()  { echo "ok   - $1"; }
bad() { echo "FAIL - $1"; FAIL=1; }

mkdir -p "$T/bin"
cat > "$T/bin/flutter" <<'S'
#!/usr/bin/env bash
echo "flutter $*" >> "$LOG"
case "$*" in
  "build macos"*) mkdir -p build/macos/Build/Products/Release/BareChat.app/Contents ;;
  "build ios"*)
    mkdir -p build/ios/iphoneos/Runner.app
    if [ -z "${STUB_NO_PLUGINS:-}" ]; then
      mkdir -p "build/ios/iphoneos/Runner.app/PlugIns/BareChat Share.appex" \
               "build/ios/iphoneos/Runner.app/PlugIns/Notification Service Extension.appex"
    fi ;;
esac
S
cat > "$T/bin/codesign" <<'S'
#!/usr/bin/env bash
echo "codesign $*" >> "$LOG"
[ "$1" = "-dv" ] && [ -n "${STUB_CODESIGN_DV_FAIL:-}" ] && exit 1
exit 0
S
cat > "$T/bin/ditto" <<'S'
#!/usr/bin/env bash
echo "ditto $*" >> "$LOG"
# ditto -c -k --keepParent <app> <zip>
app="$4"; zip="$5"
(cd "$(dirname "$app")" && /usr/bin/zip -qr "$OLDPWD/$zip" "$(basename "$app")")
S
# zip stub: logs argv then delegates to the real zip
REALZIP="$(command -v zip)"
cat > "$T/bin/zip" <<S
#!/usr/bin/env bash
echo "zip \$*" >> "\$LOG"
exec "$REALZIP" "\$@"
S
chmod +x "$T/bin/"*

mkroot() { # fresh fake repo root
  R="$T/root$1"; rm -rf "$R"; mkdir -p "$R"
  printf 'name: x\nversion: 0.6.0+2\n' > "$R/pubspec.yaml"
  # the icon stamping step has its own test (test_stamp_app_icons.py)
  mkdir -p "$R/scripts"
  printf 'import os, sys\nopen(os.environ["LOG"], "a").write("stamp " + " ".join(sys.argv[1:]) + "\\n")\n' \
    > "$R/scripts/stamp_app_icons.py"
}
run() { # script, env...
  local s="$1"; shift
  env PATH="$T/bin:$PATH" LOG="$T/log" BARECHAT_ROOT="$R" "$@" bash "$HERE/$s" >"$T/out" 2>&1
}

# --- macOS success
mkroot 1; : > "$T/log"
if run build-macos.sh; then ok "macos script exits 0"; else bad "macos script failed: $(cat "$T/out")"; fi
[ -f "$R/build/release/BareChat-0.6.0-macos.zip" ] && ok "macos zip name" || bad "macos zip name"
grep -qx -- "stamp --worktree $R" "$T/log" && ok "icons stamped into the root" || bad "icons not stamped"
grep -q '^codesign --force --deep -s - build/macos/Build/Products/Release/BareChat.app$' "$T/log" && ok "codesign args -s -" || bad "codesign args"
grep -q '^codesign -dv ' "$T/log" && ok "codesign -dv called" || bad "codesign -dv not called"
grep -q '^ditto -c -k --keepParent .*BareChat.app build/release/BareChat-0.6.0-macos.zip$' "$T/log" && ok "ditto args" || bad "ditto args"

# --- macOS falsification: codesign -dv fails
mkroot 2; : > "$T/log"
if run build-macos.sh STUB_CODESIGN_DV_FAIL=1; then bad "macos must fail when codesign -dv exits 1"; else ok "macos fails on codesign -dv exit 1"; fi
[ ! -f "$R/build/release/BareChat-0.6.0-macos.zip" ] && ok "no macos zip after failed verify" || bad "zip produced despite failed verify"

# --- iOS success
mkroot 3; : > "$T/log"
if run build-ios-unsigned.sh; then ok "ios script exits 0"; else bad "ios script failed: $(cat "$T/out")"; fi
IPA="$R/build/release/BareChat-0.6.0-ios-unsigned.ipa"
[ -f "$IPA" ] && ok "ipa name" || bad "ipa name"
grep -q '^flutter build ios --release --no-codesign$' "$T/log" && ok "flutter ios args" || bad "flutter ios args"
L="$(unzip -l "$IPA" 2>/dev/null)"
echo "$L" | grep -q 'Payload/Runner.app/PlugIns/BareChat Share.appex' && ok "Share ext in ipa" || bad "Share ext in ipa"
echo "$L" | grep -q 'Payload/Runner.app/PlugIns/Notification Service Extension.appex' && ok "NSE in ipa" || bad "NSE in ipa"

# --- iOS falsification: no PlugIns
mkroot 4; : > "$T/log"
if run build-ios-unsigned.sh STUB_NO_PLUGINS=1; then bad "ios must fail without PlugIns"; else ok "ios fails without PlugIns"; fi
ls "$R/build/release/"*.ipa >/dev/null 2>&1 && bad "ipa produced without PlugIns" || ok "no ipa without PlugIns"

[ "$FAIL" = 0 ] && echo "ALL PASS" || { echo "SOME FAILED"; exit 1; }
