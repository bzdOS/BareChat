#!/bin/bash
# 593: поле «Поиск сообщений» в комнате не принимает adb-ввод (0/9 при живом composer 9/9).
D="${BARECHAT_DEVICE:?BARECHAT_DEVICE env var must be set to the adb serial}"; T=$(date -u +%Y%m%dT%H%MZ)
adb -s $D shell uiautomator dump /sdcard/r0.xml >/dev/null 2>&1; adb -s $D pull /sdcard/r0.xml /tmp/r0.xml >/dev/null 2>&1
# находим поле поиска сообщений: самый широкий EditText верхней половины экрана
FIELD=$(python3 - <<'PY'
import re
x=open('/tmp/r0.xml',encoding='utf-8').read()
best=None
for m in re.finditer(r'<node[^>]*class="android.widget.EditText"[^>]*>',x):
    b=re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"',m.group(0))
    x1,y1,x2,y2=map(int,b.groups())
    if y2<500 and (best is None or (x2-x1)>best[2]): best=((x1+x2)//2,(y1+y2)//2,x2-x1)
print('%d %d'%(best[0],best[1]) if best else '')
PY
)
[ -z "$FIELD" ] && { echo "593: поле поиска не найдено"; exit 1; }
adb -s $D shell input tap $FIELD; sleep 4
adb -s $D shell input text "PROBE593XY"; sleep 8
adb -s $D shell uiautomator dump /sdcard/r1.xml >/dev/null 2>&1; adb -s $D pull /sdcard/r1.xml /tmp/r1.xml >/dev/null 2>&1
N=$(python3 - <<'PY'
import re
x = open('/tmp/r1.xml', encoding='utf-8').read()
m = re.search(r'text="([^"]*PROBE593XY[^"]*)"', x)
print(len(m.group(1)) if m else 0)
PY
)
cp /tmp/r1.xml .buildlogs/artifacts/593-room-search-$T.uiautomator.xml
echo "593: поле=$FIELD введено 9 символов, найдено в дампе: $N (ожидается 9)"
[ "$N" -ge 9 ] && { echo "593: PASS — ввод доходит"; exit 0; } || { echo "593: FAIL — поле не принимает ввод"; exit 1; }
