#!/bin/sh
# Capture platform goldens/frames for the renderer tests.
# One command: sh test/render/capture_goldens.sh            # desktop (Linux/Мак)
#              sh test/render/capture_goldens.sh android <device-id>
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$ROOT"
# Flutter must not run behind the session proxy (project rule).
unset HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy
FLUTTER=${FLUTTER:-flutter}
GOLDENS=test/render/goldens
SAMPLES=lib/render/samples

case "${1:-desktop}" in
  desktop)
    # Linux/Мак: перерисовать суффикс своей платформы на месте
    # (matchesGoldenFile берёт goldens/*_<platform>.png рядом с тестом).
    exec "$FLUTTER" test --update-goldens test/render/renderer_golden_test.dart
    ;;
  android)
    # Android: кадры снимает integration_test на устройстве, сюда они
    # приходят из кэша приложения (debug-сборка, adb run-as).
    DEVICE=${2:-}
    [ -n "$DEVICE" ] || { echo "usage: $0 android <device-id> (adb devices -l)" >&2; exit 2; }
    PKG=${BC_ANDROID_PACKAGE:-}
    [ -n "$PKG" ] || { echo "set BC_ANDROID_PACKAGE to the app id (adb shell pm list packages | grep -i barechat)" >&2; exit 2; }
    OUT=${FRAMES_OUT:-build/render_frames_android}
    mkdir -p "$OUT"
    "$FLUTTER" test integration_test/render_frames_test.dart \
      -d "$DEVICE" \
      --dart-define=FRAMES_OUT=cache/bc_render_frames \
      --dart-define=POINTER_JSON="$(cat "$SAMPLES/pointer.json")" \
      --dart-define=SAMPLE_JSON="$(cat "$SAMPLES/simple_description.json")" \
      --dart-define=UNKNOWN_JSON="$(cat "$SAMPLES/unknown_widget.json")"
    adb -s "$DEVICE" exec-out run-as "$PKG" tar -C cache -cf - bc_render_frames \
      | tar -xf - -C "$OUT"
    for f in "$OUT"/bc_render_frames/frame*.png; do
      [ -e "$f" ] || { echo "no frames pulled into $OUT" >&2; exit 1; }
      cp "$f" "$GOLDENS/$(basename "$f" .png)_android.png"
    done
    ;;
  *)
    echo "usage: $0 [desktop | android <device-id>]" >&2
    exit 2
    ;;
esac
