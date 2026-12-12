# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_SCENARIO_LIB
# purpose: Offline unit tests of the scenario parsing and step-check logic
#   (scenario_lib.py) and the user-name prefix of the shared stand script.
# input: none (inline fixtures only; no device, no network).
# output: unittest result; run with `python3 -m unittest test_scenario_lib`
#   from this directory.
# sideEffects: writes a temporary credentials file under a temp directory.
# END_TEST_SCENARIO_LIB

import io
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario_lib as lib  # noqa: E402

ROOM_ROW = lib.SEMANTICS_IDS["chatlist"]["room-row"]
import subprocess  # noqa: E402


def dump(*nodes):
    body = "".join(
        '<node class="android.widget.%s" text="%s" content-desc="%s" resource-id="" bounds="%s" '
        'focused="false" checked="false"/>' % n for n in nodes)
    return '<?xml version="1.0"?><hierarchy>%s</hierarchy>' % body


B = "[0,100][400,200]"


class ParseTests(unittest.TestCase):
    def test_parse_and_find(self):
        ns = lib.parse_dump(dump(("Button", "", "Назад к комнатам", B)))
        self.assertEqual(lib.center(ns[0]), (200, 150))
        self.assertIsNotNone(lib.find(ns, lib.N_BACK))
        self.assertIsNone(lib.find(ns, "нет такого"))

    def test_garbage_is_empty(self):
        self.assertEqual(lib.parse_dump("not xml"), [])

    def test_offscreen_node_is_not_found(self):
        ns = lib.parse_dump(dump(("Button", "", "Назад к комнатам", "[0,0][0,0]")))
        self.assertIsNone(lib.find(ns, lib.N_BACK))

    def test_entities_decoded(self):
        ns = lib.parse_dump(dump(("Button", "", "Реагировать: &#128077;", B)))
        self.assertIn(lib.THUMBS_UP, ns[0]["desc"])


class ConsoleTests(unittest.TestCase):
    def test_parse_console(self):
        self.assertTrue(lib.parse_console('log noise\n{"ok": true, "x": 1}\n')["ok"])
        self.assertFalse(lib.parse_console("panic: boom")["ok"])
        self.assertFalse(lib.parse_console('{"error": "e"}')["ok"])

    def test_message_received_needs_decrypted_message_from_sender(self):
        good = {"type": "m.room.message", "sender": "@p:s", "body": "hello there"}
        utd = {"type": "m.room.encrypted", "sender": "@p:s", "body": ""}
        other = {"type": "m.room.message", "sender": "@q:s", "body": "hello there"}
        self.assertTrue(lib.message_received([good], "@p:s", "hello"))
        self.assertFalse(lib.message_received([utd], "@p:s", ""))  # undecryptable never counts
        self.assertFalse(lib.message_received([other], "@p:s", "hello"))
        self.assertFalse(lib.message_received([], "@p:s", "hello"))
        self.assertEqual(lib.undecryptable([good, utd, utd]), 2)

    def test_edit_event_body_counts(self):
        edit = {"type": "m.room.message", "sender": "@p:s", "body": "* edit2 1"}
        self.assertTrue(lib.message_received([edit], "@p:s", "edit2 1"))


class ScreenTests(unittest.TestCase):
    def test_login_screen(self):
        ns = lib.parse_dump(dump(("EditText", "x", "", B), ("EditText", "", "", B), ("EditText", "", "", B),
                                 ("Button", "", "Войти", B)))
        self.assertTrue(lib.is_login_screen(ns))
        self.assertFalse(lib.is_chat_list(ns))

    def test_chat_list(self):
        ns = lib.parse_dump(dump(("View", "", "Чаты (2)", B), ("EditText", "", "", B)))
        self.assertTrue(lib.is_chat_list(ns))
        self.assertFalse(lib.is_login_screen(ns))

    def test_reaction_not_confused_with_menu_button(self):
        menu = lib.parse_dump(dump(("Button", "", "Реагировать: &#128077;", B)))
        self.assertFalse(lib.reaction_visible(menu, lib.THUMBS_UP))
        shown = lib.parse_dump(dump(("Button", "", "You and bc_and_phone reacted &#128077; — tap to toggle", B)))
        self.assertTrue(lib.reaction_visible(shown, lib.THUMBS_UP))

    def test_encrypted_marker_required(self):
        enc = lib.parse_dump(dump(("Button", "", "Вы&#10;secret 1&#10;Зашифровано&#10;Отправлено", B)))
        plain = lib.parse_dump(dump(("Button", "", "Вы&#10;secret 1&#10;Отправлено", B)))
        self.assertTrue(lib.encrypted_message_visible(enc, "secret 1"))
        self.assertFalse(lib.encrypted_message_visible(plain, "secret 1"))

    def test_edit_and_reply_modes(self):
        ns = lib.parse_dump(dump(("View", "", "Редактирование&#10;old text&#10;Печатает…", B),
                                 ("View", "", "Ответ на&#10;quoted&#10;Ответ…", B)))
        self.assertTrue(lib.edit_mode(ns, "old text"))
        self.assertFalse(lib.edit_mode(ns, "other"))
        self.assertTrue(lib.reply_mode(ns, "quoted"))

    def test_edited_message_replaced(self):
        ns = lib.parse_dump(dump(("Button", "", "Вы&#10;edit1 5", B)))
        self.assertEqual(lib.message_count(ns, "secret 5"), 0)
        self.assertEqual(lib.message_count(ns, "edit1 5"), 1)

    def test_dialogs_and_settings(self):
        ns = lib.parse_dump(dump(("TextView", "Разрешить приложению BareChat отправлять уведомления?", "", B),
                                 ("Button", "Разрешить", "", B)))
        self.assertTrue(lib.allow_dialog(ns))
        ns = lib.parse_dump(dump(("View", "", "Push-уведомления недоступны", B)))
        self.assertTrue(lib.push_unavailable_dialog(ns))
        ns = lib.parse_dump(dump(("Button", "", "Скопировать ID пользователя: @bc_and_phone:x", B)))
        self.assertTrue(lib.settings_visible(ns, "@bc_and_phone"))


def make_png(w, h, pixel_at, ctype=2, filt=0):
    import struct
    import zlib
    chans = {0: 1, 2: 3, 6: 4}[ctype]
    rows = b""
    for y in range(h):
        line = b"".join(bytes(pixel_at(x, y)[:chans]) for x in range(w))
        if filt == 1:
            line = bytes((line[i] - (line[i - chans] if i >= chans else 0)) & 255 for i in range(len(line)))
        elif filt == 2:
            above = b"".join(bytes(pixel_at(x, y - 1)[:chans]) for x in range(w)) if y else bytes(len(line))
            line = bytes((line[i] - above[i]) & 255 for i in range(len(line)))
        rows += bytes([filt]) + line
    def chunk(k, body):
        return struct.pack(">I", len(body)) + k + body + struct.pack(">I", zlib.crc32(k + body) & 0xFFFFFFFF)
    hdr = struct.pack(">IIBBBBB", w, h, 8, ctype, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", hdr) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


class VerdictTests(unittest.TestCase):
    def test_mark(self):
        self.assertEqual(lib.mark("login", True), "OK login")
        self.assertEqual(lib.mark("login", False, "no screen"), "FAIL login no screen")
        self.assertTrue(lib.mark("login", False).startswith("FAIL login "))

    def test_final_line_ok(self):
        rows = [("a", True, ["1.xml"], ""), ("b", True, ["2.xml"], "")]
        self.assertEqual(lib.final_line(rows, "release", "ab12"), "SCENARIO: OK steps=2/2 mode=release apk=ab12")

    def test_final_line_fail_names_steps(self):
        rows = [("a", True, [], ""), ("b", False, [], "x"), ("c", False, [], "")]
        self.assertEqual(lib.final_line(rows, "capture", "ab12"),
                         "SCENARIO: FAIL step=b steps=1/3 mode=capture apk=ab12 failed=b,c")

    def test_no_rows_is_not_ok(self):
        self.assertTrue(lib.final_line([], "release", "ab12").startswith("SCENARIO: FAIL"))

    def test_table_names_method_and_hash(self):
        rows = [("login", True, ["01-a.xml"], ""), ("net", False, [], "bad\tcell")]
        t = lib.steps_table(rows, "release", "ab12").splitlines()
        self.assertEqual(t[0], "# mode=release apk_sha256=ab12")
        self.assertEqual(t[2], "login\tOK\tuiautomator-dump\t01-a.xml\t")
        self.assertEqual(t[3], "net\tFAIL\tuiautomator-dump\t-\tbad cell")
        self.assertIn("png+uiautomator-dump", lib.steps_table(rows, "capture", "ab12"))

    def test_unknown_mode_refused(self):
        with self.assertRaises(ValueError):
            lib.evidence_method("debug")

    def test_mode_from_package_dump(self):
        self.assertEqual(lib.mode_from_package_dump("    flags=[ DEBUGGABLE HAS_CODE ]"), "capture")
        self.assertEqual(lib.mode_from_package_dump("    flags=[ HAS_CODE ALLOW_BACKUP ]"), "release")

    def test_network_state_words(self):
        self.assertTrue(lib.pkg_networking_allowed("im.barechat:allow"))
        self.assertFalse(lib.pkg_networking_allowed("im.barechat:deny"))
        self.assertIsNone(lib.pkg_networking_allowed(""))
        self.assertFalse(lib.chain3_enabled("chain:disabled"))
        self.assertTrue(lib.chain3_enabled("chain:enabled"))


class FlatPngTests(unittest.TestCase):
    def test_black_is_flat(self):
        self.assertTrue(lib.is_flat_png(make_png(40, 30, lambda x, y: (0, 0, 0))))

    def test_black_rgba_is_flat(self):
        self.assertTrue(lib.is_flat_png(make_png(40, 30, lambda x, y: (0, 0, 0, 255), ctype=6)))

    def test_one_odd_pixel_is_not_flat(self):
        self.assertFalse(lib.is_flat_png(make_png(40, 30, lambda x, y: (9, 9, 9) if (x, y) == (39, 29) else (0, 0, 0))))

    def test_gradient_is_not_flat(self):
        self.assertFalse(lib.is_flat_png(make_png(40, 30, lambda x, y: (x * 5, y * 5, 7))))

    def test_filtered_rows_decode(self):
        grad = lambda x, y: (x * 5, y * 5, 7)
        for f in (1, 2):
            self.assertFalse(lib.is_flat_png(make_png(40, 30, grad, filt=f)), f)
            self.assertTrue(lib.is_flat_png(make_png(40, 30, lambda x, y: (3, 4, 5), filt=f)), f)

    def test_unreadable_counts_as_flat(self):
        self.assertTrue(lib.is_flat_png(b""))
        self.assertTrue(lib.is_flat_png(b"not a png at all"))


class AccountsTests(unittest.TestCase):
    def get(self, prefix, line):
        # `get` reads the file only: no network.
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "a.env")
            with open(p, "w") as f:
                f.write(line)
            e = dict(os.environ, STAND_ACCOUNTS_FILE=p)
            e.pop("STAND_USER_PREFIX", None)
            if prefix is not None:
                e["STAND_USER_PREFIX"] = prefix
            return subprocess.run(["bash", lib.STAND_SCRIPT, "get", "phone"], env=e,
                                  capture_output=True, text=True)

    def test_prefix_default_is_linux(self):
        for pre in (None, ""):
            r = self.get(pre, "bc_lin_phone=x\n")
            self.assertEqual((r.returncode, r.stdout.strip()), (0, "bc_lin_phone"))

    def test_prefix_android(self):
        r = self.get("bc_and_", "bc_and_phone=abc=def\n")
        self.assertEqual((r.returncode, r.stdout.strip()), (0, "bc_and_phone"))

    def test_prefix_garbage_refused(self):
        for pre in ("evil", "bc_X_", "bc__", "bc_and_x", "bc_and_\n"):
            self.assertNotEqual(self.get(pre, "bc_lin_phone=x\n").returncode, 0, pre)

    def test_existing_and_lines_readable(self):
        e = dict(os.environ, STAND_USER_PREFIX="bc_and_")
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "a.env")
            with open(p, "w") as f:
                f.write("bc_and_phone=abc=def\n")
            e["STAND_ACCOUNTS_FILE"] = p
            old = os.environ.copy()
            os.environ.update(e)
            try:
                self.assertEqual(lib.password("phone"), "abc=def")
                self.assertEqual(lib.password("bc_and_phone"), "abc=def")
            finally:
                os.environ.clear()
                os.environ.update(old)
        self.assertEqual(lib.full_name("peer"), "bc_and_peer")
        self.assertEqual(lib.full_name("bc_and_peer"), "bc_and_peer")


class GateTests(unittest.TestCase):
    def test_permission_prompt_by_package(self):
        x = ('<hierarchy><node class="android.widget.Button" package="com.google.android.permissioncontroller" '
             'text="x" content-desc="" resource-id="com.android.permissioncontroller:id/permission_deny_button" '
             'bounds="[0,0][10,10]"/></hierarchy>')
        ns = lib.parse_dump(x)
        self.assertTrue(lib.permission_prompt(ns))
        self.assertIsNotNone(lib.deny_button(ns))
        self.assertFalse(lib.permission_prompt(lib.parse_dump(dump(("Button", "", "Чаты (1)", B)))))

    def test_recovery_key_dialog_closed_to_list(self):
        close_id = "im.barechat:id/" + lib.RECOVERY_CLOSE_ID
        xml = dump(
            ("View", "", "Ваш ключ восстановления", B),
            ("View", "", "Сохраните этот ключ: без него прежние сообщения не откроются на новом устройстве.", B),
            ("Button", "Копировать", "", B),
            ("Button", "Показать", "", B),
            ("Button", "Закрыть", "", B),
        ).replace('<node class="android.widget.Button" text="Закрыть" content-desc="" resource-id=""',
                  '<node class="android.widget.Button" text="Закрыть" content-desc="" resource-id="%s"' % close_id)
        ns = lib.parse_dump(xml)
        self.assertTrue(lib.recovery_key_dialog(ns))
        self.assertIsNotNone(lib.recovery_close_button(ns))

        noid = lib.parse_dump(dump(
            ("View", "", "Ваш ключ восстановления", B),
            ("Button", "Закрыть", "", B),
        ))
        self.assertFalse(lib.recovery_key_dialog(noid))
        self.assertIsNone(lib.recovery_close_button(noid))

        class Dev:
            def __init__(self):
                self.taps = []

            def tap_node(self, n):
                self.taps.append(n)

        dev = Dev()
        ok, why = lib.close_recovery_key_dialog(dev, ns, sleep=lambda *_: None)
        self.assertTrue(ok, why)
        self.assertEqual(why, "")
        self.assertEqual(len(dev.taps), 1)
        self.assertIn("Закрыть", dev.taps[0]["text"] + dev.taps[0]["desc"])

        after = lib.parse_dump(dump(("View", "", "Чаты (1)", B), ("EditText", "", "", B)))
        self.assertFalse(lib.recovery_key_dialog(after))
        self.assertTrue(lib.is_chat_list(after))

    def test_cold_start_verdict(self):
        self.assertEqual(lib.cold_start_verdict(True, False, False, False), (True, ""))
        self.assertFalse(lib.cold_start_verdict(True, True, False, False)[0])
        self.assertFalse(lib.cold_start_verdict(True, False, True, False)[0])
        self.assertFalse(lib.cold_start_verdict(False, False, False, False)[0])
        self.assertIn("again", lib.cold_start_verdict(False, False, True, False)[1])
        self.assertTrue(lib.cold_start_verdict(True, True, True, True)[0])
        # A blind window (no dump ever taken) is not "the list is absent":
        # only a taken dump may claim that.
        blind = lib.cold_start_verdict(False, False, False, False, blind_polls=8)
        self.assertFalse(blind[0])
        self.assertIn("not observed", blind[1])
        self.assertIn("never read", blind[1])
        self.assertIn("not reached", lib.cold_start_verdict(False, False, False, False, read_polls=2)[1])
        self.assertIn("2 screen read(s)", lib.cold_start_verdict(
            False, False, False, False, blind_polls=3, read_polls=2)[1])
        self.assertEqual(lib.cold_start_verdict(True, False, False, False, blind_polls=5), (True, ""))

    def test_room_preview(self):
        def rows(text):
            return lib.parse_dump(dump(("Button", "", "bc_and enc 1", "[0,675][400,777]"),
                                       ("View", "", text, "[0,675][400,777]")))
        self.assertTrue(lib.room_preview(rows("04:17&#10;peer-enc 7"), "bc_and enc 1", "peer-enc 7")[0])
        ok, why = lib.room_preview(rows("Пока нет сообщений"), "bc_and enc 1", "peer-enc 7")
        self.assertFalse(ok)
        self.assertIn("placeholder", why)
        self.assertFalse(lib.room_preview(rows("04:17&#10;secret 7"), "bc_and enc 1", "peer-enc 7")[0])
        self.assertFalse(lib.room_preview(lib.parse_dump(dump(("Button", "", "other", B))), "bc_and enc 1", "x")[0])

    def test_room_preview_clipped_row_real_frame(self):
        # Real frame of the failed step (autobuild 331db089): the room row sits at the
        # bottom edge of the list, cut to its title line, the preview node below is empty.
        here = os.path.dirname(os.path.abspath(__file__))
        with open(os.path.join(here, "testdata", "preview-row-clipped-real.xml"), encoding="utf-8") as f:
            ns = lib.parse_dump(f.read())
        ok, why = lib.room_preview(ns, "bc_and enc 082731", "peer-enc 082730")
        self.assertFalse(ok)
        self.assertIn("clipped", why)  # not a verdict on the app: the step scrolls on this

    def test_room_preview_full_row_among_rows(self):
        def rid_dump(*nodes):
            return lib.parse_dump(
                '<hierarchy>%s</hierarchy>' % "".join(
                    ('<node class="android.widget.%s" text="" content-desc="%s" resource-id="' + ROOM_ROW + '" bounds="%s"/>')
                    % n if n[0] == "Button" else
                    '<node class="android.widget.%s" text="" content-desc="%s" resource-id="" bounds="%s"/>' % n
                    for n in nodes))
        full = rid_dump(("Button", "bc_and enc 1", "[0,100][400,166]"),
                        ("View", "peer-enc 7", "[0,100][400,166]"),
                        ("Button", "other", "[0,166][400,232]"))
        self.assertTrue(lib.room_preview(full, "bc_and enc 1", "peer-enc 7")[0])
        cut = rid_dump(("Button", "other", "[0,100][400,166]"),
                       ("Button", "bc_and enc 1", "[0,816][400,851]"),
                       ("View", "", "[0,851][400,898]"))
        self.assertIn("clipped", lib.room_preview(cut, "bc_and enc 1", "peer-enc 7")[1])

    def test_raw_summary_flags_plain_reaction(self):
        enc = {"type": "m.room.encrypted", "sender": "@bc_and_phone1:s"}
        react = {"type": "m.reaction", "sender": "@bc_and_phone1:s"}
        self.assertEqual(lib.raw_summary([enc, enc], "bc_and_phone1"), (0, 2, 0))
        self.assertEqual(lib.raw_summary([enc, react], "bc_and_phone1")[0], 1)
        self.assertEqual(lib.parse_raw_line("peer raw ok room=enc plain_reactions=0 encrypted_from_sender=3 plain_messages_from_sender=0"),
                         {"plain_reactions": 0, "encrypted_from_sender": 3})
        self.assertIsNone(lib.parse_raw_line("peer raw FAIL"))

    def test_reactions_from_and_empty_bubbles(self):
        ev = [{"type": "m.reaction", "sender": "@bc_and_p:s"}, {"type": "m.room.message", "sender": "@bc_and_p:s"}]
        self.assertEqual(lib.reactions_from(ev, "bc_and_p"), 1)
        self.assertEqual(lib.reactions_from(ev, "bc_and_q"), 0)
        empty = lib.parse_dump(dump(("Button", "", "Вы&#10;Зашифровано&#10;Отправлено 17 нояб., 04:09&#10;Доставлено, Параметры сообщения", "[0,427][400,600]")))
        real = lib.parse_dump(dump(("Button", "", "Вы&#10;secret 1&#10;Зашифровано&#10;Отправлено 17 нояб., 04:09&#10;Доставлено", "[0,427][400,600]")))
        self.assertEqual((lib.empty_own_bubbles(empty), lib.empty_own_bubbles(real)), (1, 0))
        self.assertEqual(lib.empty_own_bubbles(lib.parse_dump(dump(("Button", "", "Вы&#10;Зашифровано&#10;x", "[0,0][0,0]")))), 0)
 
    def test_flags_log_repeat(self):
        txt = "      android.permission.POST_NOTIFICATIONS: granted=false, flags=[ USER_SET|USER_SENSITIVE_WHEN_GRANTED]\n"
        self.assertEqual(lib.notif_flags(txt), "granted=false flags=USER_SET|USER_SENSITIVE_WHEN_GRANTED")
        self.assertEqual(lib.notif_flags("nothing"), "absent")
        raw = "a barechat sync ok\nb unrelated\nc barechat access_token=abc\nd Sync password=x\n"
        self.assertEqual(lib.filter_log(raw), "a barechat sync ok\n")
        self.assertEqual(lib.repeat_summary([(3.0, None), (None, 70.0), (None, None)]),
                         "1/3 delivered delays=3s,none,none late=70s,never")

    def test_deny_button_is_explicit_only(self):
        def n(rid, text):
            return lib.parse_dump('<hierarchy><node class="android.widget.Button" package="p" text="%s" content-desc="" '
                                  'resource-id="%s" bounds="[0,0][10,10]"/></hierarchy>' % (text, rid))
        self.assertIsNotNone(lib.deny_button(n("com.android.permissioncontroller:id/permission_deny_and_dont_ask_again_button", "Запретить")))
        self.assertIsNone(lib.deny_button(n("com.android.permissioncontroller:id/permission_allow_button", "Разрешить")))


class PerRunDirTest(unittest.TestCase):
    def stub_run(self, parent, text, mode="release", stamp=None):
        work = lib.begin_run(parent)
        with open(os.path.join(work, "steps.tsv"), "w") as f:
            f.write(text)
        tee = lib.Tee(lib.journal_file(work), io.StringIO())
        print("journal of " + text, file=tee, flush=True)
        tee.close()
        return lib.commit_run(parent, work, mode, stamp=stamp)

    def test_two_runs_leave_two_self_contained_dirs(self):
        with tempfile.TemporaryDirectory() as parent:
            first = self.stub_run(parent, "first", stamp="20261120T101010Z")
            second = self.stub_run(parent, "second", stamp="20261120T111111Z")
            self.assertEqual(sorted(os.listdir(parent)),
                             sorted([os.path.basename(first), os.path.basename(second)]))
            for path, text in ((first, "first"), (second, "second")):
                self.assertEqual(open(os.path.join(path, "steps.tsv")).read(), text)
                self.assertIn("journal of " + text, open(os.path.join(path, lib.JOURNAL_NAME)).read())

    def test_dir_name_format(self):
        self.assertEqual(lib.run_dir_name("release", "20261120T101010Z", 123),
                         "run-release-20261120T101010Z-123")
        with self.assertRaises(ValueError):
            lib.run_dir_name("beta", "20261120T101010Z", 123)

    def test_same_name_refuses_and_keeps_the_earlier_run(self):
        with tempfile.TemporaryDirectory() as parent:
            first = self.stub_run(parent, "first", stamp="20261120T101010Z")
            work = lib.begin_run(parent)
            with self.assertRaises(FileExistsError):
                lib.commit_run(parent, work, "release", stamp="20261120T101010Z")
            lib.discard_run(work)
            self.assertEqual(os.listdir(parent), [os.path.basename(first)])
            self.assertEqual(open(os.path.join(first, "steps.tsv")).read(), "first")

    def test_old_lastrun_is_never_touched(self):
        with tempfile.TemporaryDirectory() as parent:
            old = os.path.join(parent, "lastrun-release")
            os.makedirs(old)
            with open(os.path.join(old, "steps.tsv"), "w") as f:
                f.write("old")
            final = self.stub_run(parent, "new", stamp="20261120T121212Z")
            self.assertEqual(open(os.path.join(old, "steps.tsv")).read(), "old")
            self.assertEqual(sorted(os.listdir(parent)),
                             ["lastrun-release", os.path.basename(final)])

    def test_no_variable_refuses(self):
        with self.assertRaises(SystemExit):
            lib.out_parent({})
        self.assertEqual(lib.out_parent({"SCENARIO_OUT_DIR": "/x"}), "/x")

    def test_failed_move_raises_and_leaves_no_final_dir(self):
        with tempfile.TemporaryDirectory() as parent:
            work = lib.begin_run(parent)
            os.rmdir(work)  # the new run vanished: the move must fail
            with self.assertRaises(OSError):
                lib.commit_run(parent, work, "release", stamp="20261120T101010Z")
            self.assertEqual(os.listdir(parent), [])

    def test_discard_leaves_nothing(self):
        with tempfile.TemporaryDirectory() as parent:
            lib.discard_run(lib.begin_run(parent))
            self.assertEqual(os.listdir(parent), [])


class TeeTest(unittest.TestCase):
    def test_tee_writes_file_and_stream(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "scenario.log")
            out = io.StringIO()
            tee = lib.Tee(path, out)
            print("DELAY reaction_redact_app_alive 17921 10000 load=7.32", file=tee)
            tee.flush()
            tee.close()
            line = "DELAY reaction_redact_app_alive 17921 10000 load=7.32"
            self.assertIn(line, out.getvalue())
            self.assertIn(line, open(path).read())


class RedactAliveTest(unittest.TestCase):
    NODES = lib.parse_dump(dump(("TextView", "chat", "", "[0,0][10,10]")))
    CRASH = lib.parse_dump(dump(("TextView", "BareChat keeps stopping", "", "[0,0][10,10]")))

    def v(self, b="123\n", a="123\n", log="", nodes=None, shown=False):
        return lib.redact_alive_verdict(b, a, log, nodes or self.NODES, shown)

    def test_alive(self):
        self.assertTrue(self.v()[0])

    def test_process_gone(self):
        ok, why = self.v(a="")
        self.assertFalse(ok)
        self.assertIn("died", why)

    def test_process_restarted(self):
        self.assertFalse(self.v(a="456")[0])

    def test_sigsegv_in_log(self):
        log = "A libc: Fatal signal 11 (SIGSEGV), code 1 in tid 5 (x)\n"
        self.assertEqual(len(lib.crash_lines(log)), 1)
        self.assertFalse(self.v(log=log)[0])

    def test_clean_log(self):
        self.assertEqual(lib.crash_lines("I barechat: redact ok\n"), [])

    def test_crash_window(self):
        self.assertFalse(self.v(nodes=self.CRASH)[0])

    def test_reaction_remains(self):
        self.assertFalse(self.v(shown=True)[0])

    def test_no_process_before(self):
        self.assertFalse(self.v(b="")[0])


class RedactSetupTest(unittest.TestCase):
    CHIP = ("Button", "", "You and x reacted \U0001F44D \u2014 tap to toggle", "[27,400][87,441]")
    MSG = ("View", "", "peer-enc 1\nReactions\n1 reaction", "[9,324][309,598]")

    def test_chip_found_when_message_is_a_plain_view(self):
        ns = lib.parse_dump(dump(self.MSG, self.CHIP))
        self.assertIsNotNone(lib.own_reaction_chip(ns, lib.THUMBS_UP))

    def test_chip_absent(self):
        ns = lib.parse_dump(dump(self.MSG))
        self.assertIsNone(lib.own_reaction_chip(ns, lib.THUMBS_UP))

    def test_setup_and_crash_are_told_apart(self):
        self.assertTrue(lib.is_setup_failure(lib.setup_failure("no chip")))
        ok, why = lib.redact_alive_verdict("1", "", "Fatal signal 11 (SIGSEGV)", [], False)
        self.assertFalse(ok)
        self.assertFalse(lib.is_setup_failure(why))


class RedactRecoveryTest(unittest.TestCase):
    CHIP = ("Button", "", "You and x reacted \U0001F44D \u2014 tap to toggle", "[27,400][87,441]")

    def run_step(self, pids, log):
        import scenario
        real = (scenario.time.sleep, scenario.time.monotonic)
        skew = [0.0]
        scenario.time.sleep = lambda s=0, *_: skew.__setitem__(0, skew[0] + s)
        scenario.time.monotonic = lambda: real[1]() + skew[0]
        self.addCleanup(lambda: (setattr(scenario.time, "sleep", real[0]),
                                 setattr(scenario.time, "monotonic", real[1])))
        calls = []
        pid_iter = iter(pids)
        chipnodes = lib.parse_dump(dump(self.CHIP))

        class Dev:
            made = []

            def adb(self, *a):
                if "pidof" in a:
                    return next(pid_iter)
                return log if a[:1] == ("logcat",) and "-d" in a else ""

            def nodes(self):
                return chipnodes

            def evidence(self, label):
                return label, chipnodes

            def tap_node(self, n):
                pass

        r = scenario.Runner(Dev(), {})
        r.s_relaunch = lambda: calls.append("relaunch") or (True, "", "")
        r.s_open_enc = lambda key="enc": calls.append("open_enc") or (True, "", "")
        return r.s_reaction_redact_app_alive(), calls

    def test_recovery_after_crash(self):
        (ok, _, why), calls = self.run_step(["10\n", ""], "Fatal signal 11 (SIGSEGV)")
        self.assertFalse(ok)
        self.assertEqual(calls, ["relaunch", "open_enc"])
        self.assertIn("restarted", why)

    def test_no_recovery_when_alive(self):
        (_, _, _), calls = self.run_step(["10\n", "10\n"], "")
        self.assertEqual(calls, [])

    def test_needs_recovery(self):
        self.assertTrue(lib.needs_recovery("1", "", ""))
        self.assertTrue(lib.needs_recovery("1", "2", ""))
        self.assertTrue(lib.needs_recovery("1", "1", "SIGSEGV"))
        self.assertFalse(lib.needs_recovery("1", "1", ""))


class RedactLatencyStepTest(unittest.TestCase):
    """The withdraw step measures the time until the reaction is gone and
    reports it against the explicit limit, with a fake clock and fake screens."""

    CHIP = lib.parse_dump(dump(("Button", "", "You and x reacted \U0001F44D \u2014 tap to toggle",
                                "[27,400][87,441]")))
    GONE = lib.parse_dump(dump(("View", "", "peer-enc 1\nReactions", "[9,324][309,598]")))

    def run_step(self, gone_after_s):
        import scenario
        real_monotonic, real_sleep = scenario.time.monotonic, scenario.time.sleep
        clock = [0.0]
        scenario.time.monotonic = lambda: clock[0]
        scenario.time.sleep = lambda s: clock.__setitem__(0, clock[0] + s)
        chip, gone = self.CHIP, self.GONE
        try:
            class Dev:
                def adb(self, *a):
                    return "10\n" if "pidof" in a else ""

                def nodes(self):
                    return gone if clock[0] >= gone_after_s else chip

                def evidence(self, label):
                    return label, self.nodes()

                def tap_node(self, n):
                    pass

            r = scenario.Runner(Dev(), {})
            return r.s_reaction_redact_app_alive(), r.latency
        finally:
            scenario.time.monotonic, scenario.time.sleep = real_monotonic, real_sleep

    def test_gone_after_2s_is_measured_and_reported(self):
        (ok, _, why), latency = self.run_step(2.0)
        self.assertTrue(ok)
        self.assertEqual(latency, [("reaction_redact_app_alive", 2000, 10000)])
        self.assertIn("own reaction gone after 2000 ms (limit 10000 ms)", why)

    def test_never_gone_is_late_and_fails_the_step(self):
        (ok, _, why), latency = self.run_step(1000.0)
        self.assertFalse(ok)
        self.assertEqual(latency, [("reaction_redact_app_alive", None, 10000)])
        self.assertIn("own reaction loss: not seen within 10000 ms", why)


class DeviceLockTest(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp()
        self.path = os.path.join(self.d, "dev.lock")
        self.fds = []

    def tearDown(self):
        for fd in self.fds:
            try:
                os.close(fd)
            except OSError:
                pass

    def test_missing_variable_refuses(self):
        path, wait, err = lib.lock_config({})
        self.assertIsNone(path)
        self.assertIn("SCENARIO_DEVICE_LOCK", err)

    def test_config_reads_wait(self):
        path, wait, err = lib.lock_config({"SCENARIO_DEVICE_LOCK": "/x", "SCENARIO_LOCK_WAIT": "30"})
        self.assertEqual((path, wait, err), ("/x", 30.0, None))
        self.assertEqual(lib.lock_config({"SCENARIO_DEVICE_LOCK": "/x"})[1], 0)
        self.assertIsNotNone(lib.lock_config({"SCENARIO_DEVICE_LOCK": "/x", "SCENARIO_LOCK_WAIT": "soon"})[2])

    def test_second_acquire_refused_with_holder(self):
        fd, err = lib.acquire_lock(self.path, 0, "run one")
        self.assertIsNone(err)
        self.fds.append(fd)
        fd2, err2 = lib.acquire_lock(self.path, 0, "run two")
        self.assertIsNone(fd2)
        self.assertEqual(err2, "device busy: lock %s held by pid %d (run one)" % (self.path, os.getpid()))

    def test_acquire_after_release(self):
        fd, _ = lib.acquire_lock(self.path, 0, "run one")
        lib.release_lock(fd)
        fd2, err = lib.acquire_lock(self.path, 0, "run two")
        self.assertIsNone(err)
        self.fds.append(fd2)
        self.assertEqual(lib.lock_holder(self.path), (str(os.getpid()), "run two"))

    def test_wait_gives_up_after_the_time(self):
        fd, _ = lib.acquire_lock(self.path, 0, "run one")
        self.fds.append(fd)
        now = [0.0]
        fd2, err = lib.acquire_lock(self.path, 5, "run two", sleep=lambda s: now.__setitem__(0, now[0] + s),
                                    clock=lambda: now[0])
        self.assertIsNone(fd2)
        self.assertIn("device busy", err)
        self.assertGreaterEqual(now[0], 5)

    def test_wait_succeeds_when_released_meanwhile(self):
        fd, _ = lib.acquire_lock(self.path, 0, "run one")
        now = [0.0]

        def sleep(s):
            now[0] += s
            if now[0] >= 2:
                lib.release_lock(fd)
        fd2, err = lib.acquire_lock(self.path, 30, "run two", sleep=sleep, clock=lambda: now[0])
        self.assertIsNone(err)
        self.fds.append(fd2)


class PeerSummaryTest(unittest.TestCase):
    MSG = {"type": "m.room.message", "event_id": "$4f27", "sender": "@p:s", "body": "back 9"}
    UTD = {"type": "m.room.encrypted", "event_id": "$RIo6", "sender": "@p:s", "body": ""}

    def test_line_without_undecryptable_events(self):
        self.assertEqual(lib.peer_summary("wait", "ok", "enc", 1, [self.MSG]),
                         "peer wait ok room=enc got=1 undecryptable=0")

    def test_green_line_names_the_undecryptable_event(self):
        self.assertEqual(lib.peer_summary("wait", "ok", "enc", 1, [self.MSG, self.UTD]),
                         "peer wait ok room=enc got=1 undecryptable=1 utd_events=$RIo6 utd_detail=$RIo6:other/?/sess=?/?/age=?")

    def test_fail_line_names_the_undecryptable_event(self):
        self.assertEqual(lib.peer_summary("wait3", "FAIL", "new", 0, [self.UTD, self.MSG]),
                         "peer wait3 FAIL room=new got=0 undecryptable=1 utd_events=$RIo6 utd_detail=$RIo6:other/?/sess=?/?/age=?")

    def test_redacted_encrypted_is_not_undecryptable_but_is_counted(self):
        red = dict(self.UTD, event_id="$red", redacted=True)
        self.assertEqual(lib.utd_ids([self.MSG, red]), [])
        self.assertEqual(lib.undecryptable([red, red]), 0)
        self.assertEqual(lib.redacted_encrypted([self.MSG, red, red]), 2)
        self.assertEqual(lib.peer_summary("wait", "ok", "enc", 1, [self.MSG, red, red]),
                         "peer wait ok room=enc got=1 undecryptable=0 redacted_encrypted=2")

    def test_non_redacted_encrypted_stays_undecryptable(self):
        live = dict(self.UTD, redacted=False)
        red = dict(self.UTD, event_id="$red", redacted=True)
        self.assertEqual(lib.utd_ids([live, red]), ["$RIo6"])
        self.assertEqual(lib.peer_summary("wait", "ok", "enc", 1, [live, red]),
                         "peer wait ok room=enc got=1 undecryptable=1 utd_events=$RIo6 utd_detail=$RIo6:other/?/sess=?/?/age=? redacted_encrypted=1")

    def test_event_without_redacted_key_counts_as_undecryptable(self):
        self.assertNotIn("redacted", self.UTD)
        self.assertEqual(lib.utd_ids([self.UTD]), ["$RIo6"])
        self.assertEqual(lib.redacted_encrypted([self.UTD]), 0)

    PHONE, PEER = "@bc_phone:srv.example", "@bc_peer:srv.example"

    def _utd(self, eid, sender, ts, dev="DEVICEID", sess="abcd1234ef567890"):
        return {"type": "m.room.encrypted", "event_id": eid, "sender": sender, "body": "",
                "origin_server_ts": ts, "redacted": False,
                "encrypted": {"algorithm": "m.megolm.v1.aes-sha2", "device_id": dev, "session_id": sess}}

    def test_utd_detail_names_role_device_session_algorithm_and_age(self):
        evs = [self._utd("$6mY", self.PHONE, 688000), self._utd("$91o", self.PEER, 1000000, "PD", "ffff0000aaaa"),
               dict(self.MSG, origin_server_ts=1000000)]
        line = lib.peer_summary("wait", "ok", "enc", 1, evs, self.PHONE, self.PEER)
        self.assertEqual(
            line, "peer wait ok room=enc got=1 undecryptable=2 utd_events=$6mY,$91o utd_detail="
            "$6mY:phone/DEVICEID/sess=abcd1234/m.megolm.v1.aes-sha2/age=312s;"
            "$91o:peer/PD/sess=ffff0000/m.megolm.v1.aes-sha2/age=0s")

    def test_utd_detail_accepts_localparts_and_marks_a_third_sender_other(self):
        evs = [self._utd("$x", "@third:srv.example", 5000)]
        self.assertIn("$x:other/", lib.peer_summary("wait3", "FAIL", "new", 0, evs, "bc_phone", "bc_peer"))
        evs = [self._utd("$y", self.PHONE, 5000)]
        self.assertIn("$y:phone/", lib.peer_summary("wait", "ok", "enc", 0, evs, "bc_phone", "bc_peer"))

    def test_utd_detail_has_no_user_id_or_login(self):
        evs = [self._utd("$6mY", self.PHONE, 1000), self._utd("$91o", self.PEER, 2000)]
        line = lib.peer_summary("wait", "ok", "enc", 1, evs, self.PHONE, self.PEER)
        for bad in ("bc_phone", "bc_peer", "@", "srv.example"):
            self.assertNotIn(bad, line)

    def test_utd_detail_absent_without_undecryptable_events(self):
        self.assertNotIn("utd_detail", lib.peer_summary("wait", "ok", "enc", 1, [self.MSG]))
        red = dict(self._utd("$r", self.PHONE, 1), redacted=True)
        self.assertNotIn("utd_detail", lib.peer_summary("wait", "ok", "enc", 1, [red]))

    def test_ids_and_count_come_from_the_same_events(self):
        self.assertEqual(lib.undecryptable([self.MSG, self.UTD, self.UTD]), 2)
        self.assertEqual(lib.utd_ids([self.MSG, self.UTD, self.UTD]), ["$RIo6", "$RIo6"])
        self.assertEqual(lib.utd_ids([self.MSG]), [])


class NetPhoneAfterStepTest(unittest.TestCase):
    """net_phone_message_after_restore, green and red."""

    def run_step(self, peer_ok, peer_line, shown=True):
        import scenario

        nodes = []

        class Dev:
            made = []

            def evidence(self, label):
                return label, nodes

            def nodes(self):
                return nodes

        r = scenario.Runner(Dev(), {})
        r.rooms = {"names": {"enc": "room title"}}
        nodes.extend(lib.parse_dump(dump(
            ("Button", "", "Назад к комнатам", B), ("TextView", "", "room title", B), ("EditText", "", "", B),
            ("View", "", "back " + r.stamp if shown else "other", B))))
        r.compose = lambda text, replace_existing=False: None
        r.hide_keyboard = lambda: None
        r.peer = lambda *args: (peer_ok, peer_line)
        old = os.environ.get("SCENARIO_PHONE")
        os.environ["SCENARIO_PHONE"] = "phone"
        try:
            return r.s_net_phone_after()
        finally:
            if old is None:
                os.environ.pop("SCENARIO_PHONE", None)
            else:
                os.environ["SCENARIO_PHONE"] = old

    def test_ok_when_the_expected_message_is_decrypted_and_another_event_is_not(self):
        line = "peer wait ok room=enc got=1 undecryptable=1 utd_events=$RIo6"
        ok, name, why = self.run_step(True, line)
        self.assertTrue(ok)
        self.assertEqual(name, "net-phone-sent")
        self.assertEqual(why, line)

    def test_red_when_the_expected_message_is_undecryptable(self):
        ok, _, why = self.run_step(False, "peer wait FAIL room=enc got=0 undecryptable=1 utd_events=$4f27")
        self.assertFalse(ok)
        self.assertIn("got=0", why)
        self.assertIn("undecryptable=1", why)

    def test_red_when_the_phone_does_not_show_the_message(self):
        ok, _, _ = self.run_step(True, "peer wait ok room=enc got=1 undecryptable=0", shown=False)
        self.assertFalse(ok)


class DeviceStampTest(unittest.TestCase):
    def test_good_stamp(self):
        self.assertTrue(lib.stamp_ok("11-21 13:45:09.000"))

    def test_bad_stamps(self):
        for bad in ("", "date: extra operand '%H:%M:%S.000'", "11-21 13:45:09", "x11-21 13:45:09.000\n"):
            self.assertFalse(lib.stamp_ok(bad), bad)


if __name__ == "__main__":
    unittest.main()


class PollDumpsTest(unittest.TestCase):
    def run_poll(self, appears_at_dump, timeout=10):
        clock = [100.0]
        calls = [0]

        def fetch():
            calls[0] += 1
            clock[0] += 0.2  # a dump takes time
            return calls[0] >= appears_at_dump

        def sleep(s):
            clock[0] += s
        return lib.poll_dumps(fetch, lambda d: d, lambda: clock[0], sleep, 100.0, timeout)

    def test_first_dump(self):
        found, lo, hi, _ = self.run_poll(1)
        self.assertTrue(found)
        self.assertEqual(lo, 0.0)
        self.assertAlmostEqual(hi, 0.2)
        self.assertEqual(lib.poll_text(found, lo, hi, "r"), "r shown after 0.0-0.2s")

    def test_third_dump(self):
        found, lo, hi, _ = self.run_poll(3)
        self.assertTrue(found)
        self.assertAlmostEqual(lo, 1.4)
        self.assertAlmostEqual(hi, 2.6)
        self.assertEqual(lib.poll_text(found, lo, hi, "r"), "r shown after 1.4-2.6s")

    def test_never(self):
        found, lo, hi, _ = self.run_poll(10 ** 6)
        self.assertFalse(found)
        self.assertGreaterEqual(hi, 10)
        self.assertTrue(lib.poll_text(found, lo, hi, "r").startswith("r not shown within 1"))


class FakeDev:
    """Serves queued dumps; records adb calls. kb: keyboard_shown answers in order."""

    def __init__(self, dumps, kb):
        self.dumps, self.kb, self.calls = list(dumps), list(kb), []

    def keyboard_shown(self):
        return self.kb.pop(0) if self.kb else False

    def adb(self, *a):
        self.calls.append(a)
        return ""

    def nodes(self):
        return lib.parse_dump(self.dumps.pop(0))


def three_fields():
    return dump(("EditText", "", "", "[0,100][1000,200]"), ("EditText", "", "", "[0,300][1000,400]"),
                ("EditText", "", "", "[0,500][1000,600]"))


def two_fields():
    return dump(("EditText", "", "", "[0,100][1000,200]"), ("EditText", "", "", "[0,300][1000,400]"))


class TestLoginFields(unittest.TestCase):
    def test_three_fields_by_order(self):
        f, why = lib.login_fields(FakeDev([three_fields()], []), sleep=lambda s: None)
        self.assertEqual(why, "")
        self.assertEqual(f["server"]["bounds"][1], 100)
        self.assertEqual(f["user"]["bounds"][1], 300)
        self.assertEqual(f["password"]["bounds"][1], 500)

    def test_two_fields_fail_with_reason(self):
        f, why = lib.login_fields(FakeDev([two_fields()], []), sleep=lambda s: None)
        self.assertIsNone(f)
        self.assertIn("found 2", why)
        self.assertIn("(0, 300, 1000, 400)", why)

    def test_keyboard_up_then_down_uses_second_dump(self):
        # Keyboard shown: the back key is sent and only the dump after it is read.
        dev = FakeDev([three_fields()], [True])
        f, _ = lib.login_fields(dev, sleep=lambda s: None)
        self.assertEqual(f["password"]["bounds"][1], 500)
        self.assertEqual(dev.calls, [("shell", "input", "keyevent", "KEYCODE_BACK")])

    def test_keyboard_down_sends_no_key(self):
        dev = FakeDev([three_fields()], [False])
        lib.login_fields(dev, sleep=lambda s: None)
        self.assertEqual(dev.calls, [])

    def test_identified_by_resource_id_not_order(self):
        x = ('<?xml version="1.0"?><hierarchy>'
             '<node class="android.widget.EditText" text="" content-desc="" resource-id="a:id/password" bounds="[0,100][9,200]"/>'
             '<node class="android.widget.EditText" text="" content-desc="" resource-id="a:id/server" bounds="[0,300][9,400]"/>'
             '<node class="android.widget.EditText" text="" content-desc="" resource-id="a:id/username" bounds="[0,500][9,600]"/>'
             '</hierarchy>')
        f, _ = lib.login_fields(FakeDev([x], []), sleep=lambda s: None)
        self.assertEqual(f["server"]["bounds"][1], 300)
        self.assertEqual(f["user"]["bounds"][1], 500)
        self.assertEqual(f["password"]["bounds"][1], 100)


class TestLoginSchemaIds(unittest.TestCase):
    def _xml(self, ids):
        nodes = "".join(
            '<node class="android.widget.EditText" text="" content-desc="" resource-id="%s" bounds="[0,%d][9,%d]"/>'
            % (rid, 100 + 200 * i, 200 + 200 * i) for i, rid in enumerate(ids))
        return '<?xml version="1.0"?><hierarchy>%s</hierarchy>' % nodes

    def test_schema_ids_win_over_text_hints(self):
        # ids are shuffled and one carries a misleading hint word in the description
        ids = [lib.LOGIN_IDS["password"], lib.LOGIN_IDS["homeserver"], lib.LOGIN_IDS["username"]]
        f, why = lib.login_fields(FakeDev([self._xml(ids)], []), sleep=lambda s: None)
        self.assertEqual((why, f["server"]["bounds"][1], f["user"]["bounds"][1], f["password"]["bounds"][1]),
                         ("", 300, 500, 100))

    def test_missing_id_logs_fallback(self):
        import io, contextlib
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            f, _ = lib.login_fields(FakeDev([three_fields()], []), sleep=lambda s: None)
        self.assertIn("semantics ids missing", err.getvalue())
        self.assertEqual(f["user"]["bounds"][1], 300)

    def test_ids_come_from_generated_schema(self):
        self.assertEqual(lib.LOGIN_IDS["sign-in"], lib.SEMANTICS_IDS["login"]["sign-in"])

    def test_login_screen_by_sign_in_id(self):
        x = ('<?xml version="1.0"?><hierarchy><node class="android.view.View" text="" content-desc="" '
             'resource-id="' + lib.LOGIN_IDS["sign-in"] + '" bounds="[0,0][9,9]"/></hierarchy>')
        self.assertTrue(lib.is_login_screen(lib.parse_dump(x)))
