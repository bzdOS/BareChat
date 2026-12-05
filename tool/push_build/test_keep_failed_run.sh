#!/bin/sh
# Тест сохранения красного прогона: сама функция берётся ИЗ
# рабочего push_build.sh, чтобы тест проверял настоящий код.
set -u
HERE=$(cd "$(dirname "$0")" && pwd); SCRIPT="$HERE/push_build.sh"
[ -f "$SCRIPT" ] || { echo "FAIL: нет $SCRIPT"; exit 1; }
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
sed -n '/^pb_keep_failed_run()/,/^}/p' "$SCRIPT" > "$TMP/fn.sh"
[ -s "$TMP/fn.sh" ] || { echo "FAIL: функция pb_keep_failed_run не найдена"; exit 1; }
now() { date -u +%FT%TZ; }
JOURNAL="$TMP/j.tsv"; : > "$JOURNAL"
# журнал дописывается через jappend (под $STATE/journal.lock): берём и её из скрипта
STATE="$TMP"; grep '^jappend()' "$SCRIPT" > "$TMP/ja.sh"
[ -s "$TMP/ja.sh" ] || { echo "FAIL: функция jappend не найдена"; exit 1; }
. "$TMP/ja.sh"
. "$TMP/fn.sh"
fail=0
RUN="$TMP/master.run"; mkdir -p "$RUN/scn"; echo x > "$RUN/scn/a.txt"
# 1) FAIL сохраняет каталог
pb_keep_failed_run FAIL abcdef123456 "$RUN"
n=$(ls -1d "$RUN".fail-* 2>/dev/null | wc -l | tr -d ' ')
[ "$n" -eq 1 ] || { echo "FAIL: FAIL не сохранил каталог (n=$n)"; fail=1; }
# 2) в журнале строка с путём и размером
grep -q "fail-keep" "$JOURNAL" || { echo "FAIL: сохран не записан в журнал"; fail=1; }
# 3) OK не сохраняет
pb_keep_failed_run OK abcdef123456 "$RUN"
n=$(ls -1d "$RUN".fail-* 2>/dev/null | wc -l | tr -d ' ')
[ "$n" -eq 1 ] || { echo "FAIL: OK тоже сохранил (n=$n)"; fail=1; }
# 4) держим только PB_FAIL_KEEP последних (порядок теперь по метке в имени,
#    поэтому раскладка задаётся именами, без sleep)
RUNB="$TMP/keep.run"; mkdir -p "$RUNB/scn"; echo x > "$RUNB/scn/a.txt"
i=1; while [ "$i" -le 7 ]; do
  mkdir -p "$RUNB".fail-aaaa000$i-2025112${i}T000000Z; i=$((i+1))
done
PB_FAIL_KEEP=3 pb_keep_failed_run FAIL aaaa0008 "$RUNB"
n=$(ls -1d "$RUNB".fail-* 2>/dev/null | wc -l | tr -d ' ')
[ "$n" -eq 3 ] || { echo "FAIL: держим $n != PB_FAIL_KEEP=3"; fail=1; }
for g in aaaa0006 aaaa0007 aaaa0008; do
  ls -1d "$RUNB".fail-"$g"-* >/dev/null 2>&1 \
    || { echo "FAIL: ротация удалила свежий сохран $g"; fail=1; }
done
ls -1d "$RUNB".fail-aaaa0001-* >/dev/null 2>&1 \
  && { echo "FAIL: ротация оставила старейший сохран aaaa0001"; fail=1; }
# 5) порядок ротации — по времени прогона, не по sha в имени (26.11: свежие
#    сохраны с sha8 '0…' и '6…' удалялись сразу после записи, т.к. в
#    лексикографической сортировке имён цифры стоят раньше букв a-f).
RUN2="$TMP/second.run"; mkdir -p "$RUN2/scn"; echo x > "$RUN2/scn/a.txt"
for spec in ffffff01-20251120T000000Z eeeeeeee01-20251121T000000Z \
            dddddddd01-20251122T000000Z cccccccc01-20251123T000000Z \
            bbbbbbbb01-20251124T000000Z; do
  mkdir -p "$RUN2".fail-"$spec"
done
PB_FAIL_KEEP=5 pb_keep_failed_run FAIL aaaaaaaa "$RUN2"
ls -1d "$RUN2".fail-aaaaaaaa-* >/dev/null 2>&1 \
  || { echo "FAIL: ротация удалила свежий сохран (сортировка по имени, не по времени)"; fail=1; }
[ -d "$RUN2".fail-ffffff01-20251120T000000Z ] \
  && { echo "FAIL: ротация оставила самый старый по времени сохран (ffffff01)"; fail=1; }
n=$(ls -1d "$RUN2".fail-* 2>/dev/null | wc -l | tr -d ' ')
[ "$n" -eq 5 ] || { echo "FAIL: после ротации $n != PB_FAIL_KEEP=5"; fail=1; }
# 6) отказ дописывания пина виден в журнале (26.11: pinned-runs.txt root:root 644,
#    append агента отклонён, отказ молчал — защита не включалась ни разу)
sed -n '/^pb_pin_run()/,/^}/p' "$SCRIPT" > "$TMP/pin.sh"
[ -s "$TMP/pin.sh" ] || { echo "FAIL: функция pb_pin_run не найдена"; exit 1; }
. "$TMP/pin.sh"
# отказ дописывания: путь-каталог (chmod 444 не останавливает root, каталог — никого)
mkdir "$TMP/pin-denied"
PB_PIN_FILE="$TMP/pin-denied" pb_pin_run scn-20261126-135042 2>/dev/null
grep -q "pin-fail" "$JOURNAL" \
  || { echo "FAIL: отказ дописывания пина не попал в журнал"; fail=1; }
PINF="$TMP/pin.txt"; : > "$PINF"
PB_PIN_FILE="$PINF" pb_pin_run scn-20261126-135042
grep -qxF "scn-20261126-135042" "$PINF" \
  || { echo "FAIL: пин не дописан в доступный файл"; fail=1; }
[ "$fail" = 0 ] && echo "keep-failed-run: PASS"
exit "$fail"
