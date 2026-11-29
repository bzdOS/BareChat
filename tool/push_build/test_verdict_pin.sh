#!/bin/sh
# Тест пина провалившегося прогона  сам pb_pin_run берётся
# ИЗ РАБОЧЕГО push_build.sh (вырезается по имени функции), чтобы тест
# проверял настоящий код, а не его копию.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$HERE/push_build.sh"
[ -f "$SCRIPT" ] || { echo "FAIL: нет $SCRIPT"; exit 1; }
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
sed -n '/^pb_pin_run()/,/^}/p' "$SCRIPT" > "$TMP/fn.sh"
[ -s "$TMP/fn.sh" ] || { echo "FAIL: функция pb_pin_run не найдена в push_build.sh"; exit 1; }
. "$TMP/fn.sh"
PF="$TMP/pins.txt"
fail=0
# 1) FAIL-прогон дописывается
PB_PIN_FILE="$PF" pb_pin_run scn-run-a
[ "$(cat "$PF" 2>/dev/null)" = "scn-run-a" ] || { echo "FAIL: прогон не пиннут"; fail=1; }
# 2) повтор не дублирует строку
PB_PIN_FILE="$PF" pb_pin_run scn-run-a
[ "$(wc -l < "$PF")" -eq 1 ] || { echo "FAIL: дубль строки пина"; fail=1; }
# 3) пустое имя не пишется
PB_PIN_FILE="$PF" pb_pin_run ""
[ "$(wc -l < "$PF")" -eq 1 ] || { echo "FAIL: пустой прогон что-то записал"; fail=1; }
# 4) пин-файл в новом каталоге создаётся
PB_PIN_FILE="$TMP/new/dir/pins.txt" pb_pin_run scn-2
[ -f "$TMP/new/dir/pins.txt" ] || { echo "FAIL: каталог пин-файла не создан"; fail=1; }
[ "$fail" = 0 ] && echo "verdict-pin: PASS"
exit "$fail"
