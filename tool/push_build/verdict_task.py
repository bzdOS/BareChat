#!/usr/bin/env python3
"""Красный вердикт автосборки = открытая задача с хозяином; зелёный её закрывает.

21.11: вердикт был сообщением. Задачу включения платформ закрыли при LINUX FAIL | WINDOWS FAIL,
красные дорожки остались без задачи; правило текстом головам не помогло. Здесь состояние держит
сам вердикт: на каждую платформу не больше одной открытой задачи с меткой verdict-red-<платформа>.
08.12, пункт (4) эпика тестов (правило владельца «тесты надо асап переделывать»): в задачу «красная»
идёт только вердикт по коммиту, у которого ещё нет более нового проверенного потомка на master.
Поздний красный по предку — строка в журнале (verdict-task.log + строка вердикта в журнале хаба),
без задачи. Проверенный потомок = коммит на master правее предка, у которого вердикт этой же
платформы был OK. История вердиктов — verdict-history.tsv рядом с логом (пишется с этого коммита
скрипта; чего нет в истории — не считается проверенным, красный получает задачу). Предковость — git merge-base --is-ancestor по канону: сначала воркtree автосборки (свежие коммиты
появляются там раньше остальных; .git там — gitfile, в списке идёт корень воркtree), затем клон
хранилища, фолбэк — сам канон. Список — в VERDICT_TASK_GIT_DIRS через запятую.
Настройка только из окружения: VERDICT_TASK_HUB, VERDICT_TASK_LOG, VERDICT_TASK_OWNER,
VERDICT_TASK_PROJECT (обязательные; без любой — строка в stderr и выход 0), VERDICT_TASK_GIT_DIRS.
Ретраев, маскирующих нестабильность, нет: нестабильный шаг — дефект со своим классом.
08.12 12:13, поправка к закону о классе (слово владельца «все что красное нужно рефакторить
как и ядро так и тесты»): задача красного вердикта несёт тег defect рядом с verdict-red-<платформа>;
два зелёных подряд задачу НЕ закрывают — в задачу идёт строка «зелёный ×2 на <sha>: закрывает
ведущая основанием по закону о классе (класс, места, рефакторинг кода, рефакторинг тестов, страж)».
Зелёный вердикт — условие, не закрытие; закрывает ведущая.
13.12, две линии в одной автосборке (master — 0.6.x, integration/trunk — 0.7.0, чередует
ops/autobuild-line.sh): линия коммита — первая из PB_WATCH_LINES, предком вершины которой он является;
не доказано — PB_WATCH_REF тика; нет и его — master. У master метки и файлы состояния прежние; у другой
линии к ним добавлен её ярлык (verdict-red-trunk-windows, verdict-green.trunk-windows), и в тексте задачи
стоит имя линии. До этого красный integration/trunk заводил задачу «АВТОСБОРКА master КРАСНАЯ», а
зелёные master шли в счёт её закрытия.
Читает строку вердикта со stdin. Ошибка здесь не должна ронять автосборку: выход всегда 0.
"""
import json, os, re, subprocess, sys, time

HUB = os.environ.get("VERDICT_TASK_HUB", "")
LOG = os.environ.get("VERDICT_TASK_LOG", "")
LOGDIR = os.path.dirname(LOG)
OWNER = os.environ.get("VERDICT_TASK_OWNER", "")
PROJECT = os.environ.get("VERDICT_TASK_PROJECT", "")
CLOSE_MARK = "зелёный ×2 на "
GIT_DIRS = [p for p in os.environ.get("VERDICT_TASK_GIT_DIRS", "").split(",") if p]
LINES = os.environ.get("PB_WATCH_LINES", "refs/heads/master refs/heads/integration/trunk").split()


def hub(*a):
    return subprocess.run([HUB, *a], capture_output=True, text=True, timeout=60)


def is_ancestor(a, b):
    """a предок b (или равны) в каноне. rc 0 = да; rc 1 без «Not a valid object name» = нет;
    объект неизвестен репозиторию — пробуем следующий канон; ничего не доказано = False."""
    for g in GIT_DIRS:
        if not os.path.exists(g):
            continue
        try:
            r = subprocess.run(["git", "-C", g, "merge-base", "--is-ancestor", a, b],
                               capture_output=True, text=True, timeout=30)
        except Exception:
            continue
        if r.returncode == 0:
            return True
        if r.returncode == 1 and "Not a valid object name" not in (r.stderr or ""):
            return False
    return False


def line_of(sha):
    """Линия коммита: (имя, ярлык). Ярлык пуст у master — его метки и файлы прежние."""
    name = ""
    for ref in LINES:
        if is_ancestor(sha, ref):
            name = ref
            break
    name = name or os.environ.get("PB_WATCH_REF", "") or "refs/heads/master"
    name = re.sub(r"^refs/heads/", "", name)
    if name == "master":
        return name, ""
    return name, re.sub(r"[^a-z0-9]+", "-", name.split("/")[-1].lower()).strip("-") + "-"


def step_key(part):
    """Ключ шага части вердикта платформы: ПОСЛЕДНИЙ step=<x>, где x не run и не «-»; иначе первый
    step=; иначе «-». Только [a-z0-9_-], не длиннее 60."""
    vals = re.findall(r"step=(\S+)", part, re.I)
    vals = [re.sub(r"[^a-z0-9_-]", "", v.lower()) for v in vals]
    good = [v for v in vals if v and v not in ("run", "-")]
    key = good[-1] if good else (vals[0] if vals and vals[0] else "-")
    return key[:60]


def tag_norm(t):
    """Метка так, как её хранит хаб: «_» в ключе шага там становится «-» (13.12: шаг
    media_offline_send лёг меткой verdict-step-windows-media-offline-send, и поиск по ключу с «_»
    её не находил — повторный красный того же шага завёл бы вторую задачу)."""
    return re.sub(r"[^a-z0-9]+", "-", str(t).lower().lstrip("#")).strip("-")


def has_tag(x, tag):
    return tag_norm(tag) in {tag_norm(t) for t in (x.get("tags") or [])}


def find_step_task(tasks, plat, key, lab=""):
    """Открытая задача этого шага и платформы: по метке verdict-step-<плат>-<ключ>; иначе старая
    (verdict-red-<плат> без verdict-step-*), в тексте которой есть step=<ключ>."""
    stag = "verdict-step-%s%s-%s" % (lab, plat.lower(), key)
    for x in tasks:
        if has_tag(x, stag):
            return x
    if key == "-":
        return None
    rtag = "verdict-red-" + lab + plat.lower()
    pat = re.compile(r"step=" + re.escape(key) + r"(?![A-Za-z0-9_-])", re.I)
    for x in tasks:
        tg = x.get("tags") or []
        if has_tag(x, rtag) and not any(tag_norm(t).startswith("verdict-step-") for t in tg) \
                and pat.search(x.get("text") or ""):
            return x
    return None


def hist_path():
    return os.path.join(LOGDIR, "verdict-history.tsv")


def hist_load():
    rows = []
    try:
        with open(hist_path()) as f:
            for ln in f:
                p = ln.rstrip("\n").split("\t")
                if len(p) == 4:
                    rows.append((p[0], p[1], p[2], p[3]))
    except OSError:
        pass
    return rows


def hist_add(sha, plat, st):
    try:
        with open(hist_path(), "a") as f:
            f.write("%s\t%s\t%s\t%d\n" % (sha, plat, st, int(time.time())))
    except OSError:
        pass


def verified_descendant(sha, plat, rows):
    """Более новый потомок sha на master с зелёным вердиктом той же платформы."""
    for (dsha, dplat, dst, _ts) in rows:
        if dplat == plat and dst == "OK" and dsha != sha and is_ancestor(sha, dsha):
            return dsha
    return None


def main():
    t = sys.stdin.read()
    m = re.search(r"push_build verdict (\w+): (.*)", t, re.S)
    if not m:
        return
    sha, body = m.group(1), m.group(2)
    line, lab = line_of(sha)
    r = hub("task", "list", "-p", PROJECT, "--status", "open", "--json")
    try:
        d = json.loads(r.stdout)
        tasks = d.get("tasks", d) if isinstance(d, dict) else d
    except Exception:
        return
    out = []
    for part in body.split(" | "):
        pm = re.match(r"\s*(ANDROID|LINUX|WINDOWS) (\S+)", part)
        if not pm:
            continue
        plat, st = pm.group(1), pm.group(2)
        # Собрано без прогона сценария — не зелёное: цель требует сценарий на каждой платформе.
        if st == "OK" and re.search(r"scenario=none", part, re.I):
            st = "OK-БЕЗ-СЦЕНАРИЯ"
            part = "КРАСНОЕ ИЗ-ЗА ОДНОГО: СЦЕНАРИЙ НА ПЛАТФОРМЕ НЕ ЗАПУСКАЛСЯ (scenario=none) — шаг сценария в автосборку не включён; сборка есть, остальное в строке (например prune) платформу красной не делает. Строка вердикта: " + part.strip()
        if st == "BUSY":
            out.append("%s busy %s: yellow, no task change" % (plat, sha))
            continue
        hist_add(sha, plat, st)
        tag = "verdict-red-" + lab + plat.lower()
        mine = [x for x in tasks if has_tag(x, tag)]
        # Один зелёный после серии красных — не починка (плавающий отказ Android 21.11 закрыл задачу
        # одним проходом). Основание для закрытия — после двух зелёных вердиктов подряд на разных
        # коммитах; саму задачу не закрывает никто, кроме ведущей (поправка 08.12 12:13).
        sf = os.path.join(LOGDIR, "verdict-green.%s%s" % (lab, plat.lower()))
        mf = os.path.join(LOGDIR, "verdict-greenx2.%s%s" % (lab, plat.lower()))
        if st != "OK":
            try: os.remove(sf)
            except OSError: pass
            try: os.remove(mf)
            except OSError: pass
        if st == "OK":
            try: greens = set(open(sf).read().split())
            except OSError: greens = set()
            greens.add(sha)
            open(sf, "w").write("\n".join(sorted(greens)) + "\n")
            if mine and len(greens) < 2:
                out.append("%s green %s: first green, %s stays open" % (plat, sha, mine[0]["id"]))
                continue
            flagged = ""
            try: flagged = open(mf).read().strip()
            except OSError: pass
            if mine and flagged != sha:
                close_line = ("зелёный ×2 на %s: закрывает ведущая основанием по закону о классе "
                              "(класс, места, рефакторинг кода, рефакторинг тестов, страж)" % sha)
                for x in mine:
                    txt = (x.get("text") or "").rstrip()
                    # Состояние — сам текст задачи: строка «зелёный ×2» уже есть — не дописывать
                    # (08.12: флаг хранил один sha, и каждый новый зелёный тик дописывал её снова).
                    if CLOSE_MARK in txt:
                        out.append("%s green %s: close line already on %s" % (plat, sha, x["id"]))
                        continue
                    new = (txt + "\n\n" + close_line) if txt else close_line
                    c = hub("task", "update", str(x["id"]), "--text", new, "--by", "autobuild")
                    out.append("%s green %s: green x2 %s — stays open, close line appended rc=%s %s" % (plat, sha, x["id"], c.returncode, (c.stderr or c.stdout).strip()[:200]))
                open(mf, "w").write(sha + "\n")
            elif mine:
                out.append("%s green %s: close line already on %s" % (plat, sha, mine[0]["id"]))
        else:
            late = verified_descendant(sha, plat, hist_load())
            if late:
                out.append("%s red %s: late red on ancestor, verified descendant %s green %s — journal line only, no task" % (plat, sha, late, plat))
                continue
            key = step_key(part)
            target = find_step_task(tasks, plat, key, lab)
            if target:
                txt = (target.get("text") or "").rstrip()
                if sha[:12] in txt:
                    out.append("%s red %s: step %s already noted on %s" % (plat, sha, key, target["id"]))
                    continue
                add_line = "красный снова на %s %s: %s" % (
                    sha[:12], time.strftime("%Y-%m-%d %H:%M:%S UTC", time.gmtime()), part.strip()[:300])
                new = (txt + "\n\n" + add_line) if txt else add_line
                c = hub("task", "update", str(target["id"]), "--text", new, "--by", "autobuild")
                out.append("%s red %s: step %s line appended to %s rc=%s %s" % (plat, sha, key, target["id"], c.returncode, (c.stderr or c.stdout).strip()[:200]))
                continue
            text = ("АВТОСБОРКА %s КРАСНАЯ, платформа %s, шаг %s (коммит %s): %s. Задачу завёл сам вердикт автосборки. "
                    "Зелёный вердикт — условие, не закрытие: закрывает ведущая основанием по закону о классе "
                    "(класс, места, рефакторинг кода, рефакторинг тестов, страж) после двух зелёных подряд на %s. "
                    "Хозяин — ведущая сессия: причина замером (код или среда), правка, следующий вердикт. "
                    "Журнал — рядом с журналом автосборки." % (line, plat, key, sha, part.strip()[:500], line))
            c = hub("task", "add", text, "-p", PROJECT, "-i", "high", "--cat", "technical",
                    "--tag", "%s,defect,verdict-step-%s%s-%s" % (tag, lab, plat.lower(), key),
                    "--assignee", OWNER, "--by", "autobuild")
            out.append("%s red %s: add step %s rc=%s %s" % (plat, sha, key, c.returncode, (c.stdout or c.stderr).strip()[:120]))
    with open(LOG, "a") as f:
        for l in out:
            f.write(l + "\n")


missing = [n for n, v in (("VERDICT_TASK_HUB", HUB), ("VERDICT_TASK_LOG", LOG),
                          ("VERDICT_TASK_OWNER", OWNER), ("VERDICT_TASK_PROJECT", PROJECT)) if not v]
if missing:
    sys.stderr.write("verdict_task: env not set: %s; nothing done\n" % ",".join(missing))
    sys.exit(0)
try:
    main()
except Exception as e:
    try:
        open(LOG, "a").write("error: %r\n" % (e,))
    except Exception:
        pass
sys.exit(0)
