#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_GEN_SCHEMA
# purpose: Generate the Dart constants for widget keys and semantics
#   identifiers from the project markup data file.
# intent: Tests, the UI and the stand drivers name a widget by one constant
#   instead of a string repeated by hand; the data file is the only source.
# context: usage is gen_schema.py [--xml PATH] [--xsd PATH] [--out PATH]
#   [--finders-out PATH] [--steps-dir DIR] [--ids-rs-out PATH]. One run writes the keys file, the
#   test finders file, the scenario step tables (tool/scenario/generated, see generate_steps) and
#   the Rust semantics ids the core reads. The data file is validated first; an invalid file writes nothing.
#   Output order follows the data file, so the result is deterministic.
# END_GEN_SCHEMA

import argparse
import os
import sys
import xml.etree.ElementTree as ET

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import check_schema_xsd  # noqa: E402

DEFAULT_XML = os.path.join(ROOT, "schema", "barechat.xml")
DEFAULT_XSD = os.path.join(ROOT, "schema", "barechat.xsd")
DEFAULT_OUT = os.path.join(ROOT, "lib", "barechat", "ui", "generated", "keys.g.dart")

# REUSE-IgnoreStart
# Text the generator writes into its output, not this file's own licence line.
HEADER = (
    "// GENERATED — do not edit, run python3 scripts/gen_schema.py\n"
    "//\n"
    "// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat\n"
    "//\n"
    "// SPDX-License-Identifier: AGPL-3.0-or-later\n"
    "\n"
    "import 'package:flutter/foundation.dart' show ValueKey;\n"
)
# REUSE-IgnoreEnd

# REUSE-IgnoreStart
# Text the generator writes into its output, not this file's own licence line.
FINDERS_HEADER = (
    "// GENERATED — do not edit, run python3 scripts/gen_schema.py\n"
    "//\n"
    "// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat\n"
    "//\n"
    "// SPDX-License-Identifier: AGPL-3.0-or-later\n"
    "\n"
    "import 'package:barechat/barechat/ui/generated/keys.g.dart';\n"
    "import 'package:flutter/foundation.dart' show ValueKey;\n"
    "import 'package:flutter_test/flutter_test.dart';\n"
)
# REUSE-IgnoreEnd

# REUSE-IgnoreStart
# Text the generator writes into its output, not this file's own licence line.
INSPECT_HEADER = (
    "// GENERATED — do not edit, run python3 scripts/gen_schema.py\n"
    "//\n"
    "// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat\n"
    "//\n"
    "// SPDX-License-Identifier: AGPL-3.0-or-later\n"
)
# REUSE-IgnoreEnd

DEFAULT_FINDERS = os.path.join(ROOT, "test", "barechat", "support", "finders.g.dart")

DART_RESERVED = {
    "abstract", "as", "assert", "async", "await", "break", "case", "catch",
    "class", "const", "continue", "default", "do", "else", "enum", "extends",
    "false", "final", "finally", "for", "if", "in", "is", "new", "null",
    "rethrow", "return", "super", "switch", "this", "throw", "true", "try",
    "var", "void", "while", "with",
}


# START_CAMEL
# purpose: Turn a hyphenated identifier into lowerCamelCase or UpperCamelCase.
# input: ident: str — e.g. stay-signed-in; upper: bool.
# output: str — e.g. staySignedIn or StaySignedIn.
# END_CAMEL
def camel(ident, upper=False):
    parts = [p for p in ident.replace("_", "-").split("-") if p]
    out = "".join(p[:1].upper() + p[1:] for p in parts)
    if not upper:
        out = out[:1].lower() + out[1:]
        if out in DART_RESERVED:
            out += "_"
    elif out[:1].isdigit():
        out = "S" + out
    return out


def quote(value):
    return "'" + value.replace("\\", "\\\\").replace("'", "\\'").replace("$", "\\$") + "'"


# START_FIELD
# purpose: Format one static const field the way dart format would.
# input: name: str; expr: str — the initializer.
# output: str — one or two lines, no trailing newline.
# END_FIELD
def field(name, expr):
    line = "  static const %s = %s;" % (name, expr)
    if len(line) <= 80:
        return line
    return "  static const %s =\n      %s;" % (name, expr)


# START_PARAM_KEY
# purpose: Format one parameterised key function; its key is the prefix plus the parameter.
# input: name: str; prefix: str — the key text before the parameter; param: str; ptype: str —
#   the Dart type of the parameter (String, int or String?).
# output: str — one or two lines, no trailing newline.
# END_PARAM_KEY
def param_key(name, prefix, param, ptype="String"):
    text = quote(prefix)[:-1] + "$" + param + "'"
    line = "  static ValueKey<String> %s(%s %s) =>" % (name, ptype, param)
    expr = "ValueKey<String>(%s);" % text
    if len(line) + 1 + len(expr) <= 80:
        return line + " " + expr
    return line + "\n      " + expr


# START_GENERATE
# purpose: Build the Dart source text from the data file.
# input: xml: str — path of the validated data file.
# output: str — the Dart source.
# END_GENERATE
def generate(xml):
    root = ET.parse(xml).getroot()
    chunks = []
    for screen in root.findall("screen"):
        cls = camel(screen.get("id"), upper=True)
        widgets = screen.findall("widget")
        ids = [field(camel(w.get("id")), quote(w.get("semantics-id"))) for w in widgets]
        keys = [
            param_key(camel(w.get("id")), w.get("key"), w.get("param"),
                      w.get("param-type", "String"))
            if w.get("param")
            else field(camel(w.get("id")), "ValueKey<String>(%s)" % quote(w.get("key")))
            for w in widgets
            if w.get("key")
        ]
        chunks.append(
            "abstract final class %sIds {\n%s\n}\n" % (cls, "\n".join(ids))
        )
        if keys:
            chunks.append(
                "abstract final class %sKeys {\n%s\n}\n" % (cls, "\n".join(keys))
            )
    return HEADER + "\n" + "\n".join(chunks)


# START_GETTER
# purpose: Format one static Finder getter the way dart format would.
# input: name: str; expr: str — the finder expression.
# output: str — one or two lines, no trailing newline.
# END_GETTER
def getter(name, expr):
    line = "  static Finder get %s => %s;" % (name, expr)
    if len(line) <= 80:
        return line
    return "  static Finder get %s =>\n      %s;" % (name, expr)


# purpose: (screen class, widget) of every widget whose key takes a parameter.
def param_widgets(root):
    return [(camel(s.get("id"), upper=True), w) for s in root.findall("screen")
            for w in s.findall("widget") if w.get("key") and w.get("param")]


# START_CHECK_STEP_PARAMS
# purpose: Refuse a step whose param and key do not fit the widget it names.
# intent: a parameterised key cannot be built without the parameter, and a parameter nobody reads
#   would let a step look narrower than it is.
# input: root: the parsed data file.
# output: none; SystemExit naming the step.
# END_CHECK_STEP_PARAMS
def check_step_params(root):
    parametrised = {w.get("semantics-id") for _, w in param_widgets(root)}
    for scn in root.findall("scenario"):
        for st in scn.findall("step"):
            sid, by_key = st.get("semantics-id"), st.get("by") == "key"
            if st.get("param") is not None and not (by_key and sid in parametrised):
                raise SystemExit("step %s: param needs by=\"key\" and a widget with a parameterised key" % st.get("id"))
            if by_key and sid in parametrised and st.get("param") is None:
                raise SystemExit("step %s: the key of %s needs a param" % (st.get("id"), sid))


# START_GENERATE_FINDERS
# purpose: Build the Dart test finders source from the data file.
# input: xml: str — path of the validated data file.
# output: str — the Dart source; one Finders class per screen.
# END_GENERATE_FINDERS
def generate_finders(xml):
    root = ET.parse(xml).getroot()
    chunks = []
    for screen in root.findall("screen"):
        cls = camel(screen.get("id"), upper=True)
        lines = []
        for w in screen.findall("widget"):
            name = camel(w.get("id"))
            lines.append(
                getter(name, "find.bySemanticsIdentifier(%sIds.%s)" % (cls, name))
            )
            if w.get("key") and w.get("param"):
                lines.append(
                    "  static Finder %s(%s %s) =>\n      find.byKey(%sKeys.%s(%s));"
                    % (camel(w.get("id") + "-by-key"), w.get("param-type", "String"),
                       w.get("param"), cls, name, w.get("param"))
                )
            elif w.get("key"):
                lines.append(
                    getter(
                        camel(w.get("id") + "-by-key"),
                        "find.byKey(%sKeys.%s)" % (cls, name),
                    )
                )
        chunks.append(
            "abstract final class %sFinders {\n%s\n}\n" % (cls, "\n".join(lines))
        )
    # semantics id -> ValueKey for every widget with a plain key, so the generic scenario test
    # can resolve a step with by="key" from the id column alone
    entries = []
    for screen in root.findall("screen"):
        cls = camel(screen.get("id"), upper=True)
        for w in screen.findall("widget"):
            if w.get("key") and not w.get("param"):
                entries.append("  %sIds.%s: %sKeys.%s," % (cls, camel(w.get("id")), cls, camel(w.get("id"))))
    chunks.append(
        "const Map<String, ValueKey<String>> keysBySemanticsId = {\n%s\n};\n" % "\n".join(entries)
    )
    # the same for parameterised keys: the step names the parameter, the app's own key function builds the key
    factories = []
    for cls, w in param_widgets(root):
        name = camel(w.get("id"))
        build = "%sKeys.%s" % (cls, name)
        if w.get("param-type") == "int":
            build = "(v) => %s(int.parse(v))" % build
        factories.append("  %sIds.%s: %s," % (cls, name, build))
    if factories:
        chunks.append(
            "final Map<String, ValueKey<String> Function(String)> keyFactoriesBySemanticsId = {\n%s\n};\n"
            % "\n".join(factories)
        )
    return FINDERS_HEADER + "\n" + "\n".join(chunks)


DEFAULT_HEADLESS_DIR = os.path.join(ROOT, "test", "barechat", "generated")

# REUSE-IgnoreStart
# Text the generator writes into its output, not this file's own licence line.
HEADLESS_HEADER = (
    "// GENERATED — do not edit, run python3 scripts/gen_schema.py\n"
    "//\n"
    "// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat\n"
    "//\n"
    "// SPDX-License-Identifier: AGPL-3.0-or-later\n"
    "\n"
    "import 'package:barechat/barechat/barechat_backend.dart';\n"
    "import 'package:barechat/barechat/ui/login.dart';\n"
    "import 'package:barechat/config/setting_keys.dart';\n"
    "import 'package:barechat/l10n/l10n.dart';\n"
    "import 'package:barechat/l10n/l10n_en.dart';\n"
    "import 'package:flutter/material.dart';\n"
    "import 'package:flutter_test/flutter_test.dart';\n"
    "import 'package:mocktail/mocktail.dart';\n"
    "import 'package:shared_preferences/shared_preferences.dart';\n"
    "\n"
    "import '../../mocks/mock_matrix_backend.dart';\n"
    "import '../support/finders.g.dart';\n"
)
# REUSE-IgnoreEnd

HEADLESS_PROLOGUE = """
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MockMatrixBackend mock;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
    mock = MockMatrixBackend();
    when(() => mock.discoverHomeserver(any()))
        .thenAnswer((_) async => 'https://example.org');
    when(() => mock.login(any(), any(), any())).thenAnswer(
        (_) async => throw Exception('403 Forbidden: M_FORBIDDEN wrong password'));
    BareChatBackend.injectTestBackend(mock);
  });

  tearDown(BareChatBackend.resetBackend);

  testWidgets('scenario SCN', (tester) async {
    final handle = tester.ensureSemantics();
    tester.view.physicalSize = const Size(400, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCLogin(),
      ),
    );
    await tester.pumpAndSettle();
"""


# REUSE-IgnoreStart
# Text the generator writes into its output, not this file's own licence line.
HEADLESS_LOGOUT_HEADER = (
    "// GENERATED — do not edit, run python3 scripts/gen_schema.py\n"
    "//\n"
    "// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat\n"
    "//\n"
    "// SPDX-License-Identifier: AGPL-3.0-or-later\n"
    "\n"
    "import 'package:barechat/barechat/barechat_backend.dart';\n"
    "import 'package:barechat/barechat/domain/models.dart';\n"
    "import 'package:barechat/barechat/ui/chat_list.dart';\n"
    "import 'package:barechat/barechat/ui/login.dart';\n"
    "import 'package:barechat/l10n/l10n.dart';\n"
    "import 'package:barechat/l10n/l10n_en.dart';\n"
    "import 'package:flutter/material.dart';\n"
    "import 'package:flutter_test/flutter_test.dart';\n"
    "import 'package:go_router/go_router.dart';\n"
    "import 'package:intl/date_symbol_data_local.dart';\n"
    "import 'package:shared_preferences/shared_preferences.dart';\n"
    "\n"
    "import '../support/finders.g.dart';\n"
)
# REUSE-IgnoreEnd

HEADLESS_LOGOUT_PROLOGUE = """
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeDateFormatting();
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  testWidgets('scenario SCN', (tester) async {
    final handle = tester.ensureSemantics();
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => BCChatList(
            rooms: [
              BCRoom('!r:localhost', name: 'Room', membership: BCMembership.join),
            ],
            isLoggedIn: true,
          ),
        ),
        GoRoute(path: '/bc/login', builder: (context, state) => const BCLogin()),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
"""

# Scenarios run only by the generic widget test (test/barechat/schema_scenarios_test.dart), which
# reads their step tables: no generated Dart test for them, but their steps are still checked here.
DRIVER_ONLY_SCENARIOS = {"empty-account-rows", "hub-find-project-narrow", "hub-find-project-wide",
                         "agent-outward-confirm", "agent-hub-task-refused", "agent-chat-manage", "agent-setup", "shell-wide",
                         "new-group", "access-token", "backup-recovery-key", "backup-unsaved-key", "backup-lost-key", "login-wide",
                         "peer-edit-history",
                         "hub-row-status", "hub-key-revoked", "whats-new", "hub-board-graph", "settings-sections", "hub-reports",
                         "open-room", "send-message", "receive-message", "reaction", "restart",
                         "exit-guard", "switch-account",
                         "delete-own", "attach-preparing", "send-file", "send-image", "receive-file", "receive-image",
                         "receive-video", "receive-voice", "receive-sticker",
                         "send-sticker-own-photo", "send-sticker-from-jpeg-photo",
                         "edit-own", "agent-model-switch", "agent-conversation-kept",
                          "agent-without-login", "register", "send-video-note",
                          "report-message", "ignore-user",
                          "room-settings-presence", "agent-settings-presence",
                          "chatlist-presence",
                          "user-settings-presence", "app-settings-presence",
                          "media-settings-presence", "adaptive-shell-presence",
                          "spaces-sidebar",
                          "agent-mcp-presence", "backup-presence",
                          "startup-error-presence", "startup-error-reset-unsent",
                          "agent-settings-keys", "agent-settings-access",
                          "chatlist-sections",
                          "user-settings-loading", "room-settings-encryption",
                          "hub-local-tasks", "hub-task-text", "hub-connect", "hub-key-unavailable",
                         "hub-load-resumes",
                         # wave 1 of the media place: the same tables run on the
                         # console driver against the real core
                         "receive-archive", "receive-nonlatin", "receive-image-exif",
                         "receive-images-multi", "receive-video-note", "receive-file-large",
                         "send-archive", "send-nonlatin", "send-image-exif",
                         "send-images-multi", "send-video", "send-sticker", "send-voice",
                         "send-file-large",
# wave 2 (offline/network): the trunk net_cut family runs
# on both drivers; offline-send and cancel-upload are headless-only (their
# durable queue across a cut is the widget stub's; cancel-upload's control:*
# backend-emit steps cover it, dev measurement 00:12). The offline-send verb
# itself is exercised in console by console-offline-send.
                         "net-cut", "b-send-offline", "net-restore",
                         "receive-after-restore", "send-after-restore",
                         "offline-send", "cancel-upload",
                         "account-switch-account", "account-switch-add",
                         "account-switch-logout", "url-preview-dismiss",
                         "settings-account-switch",
                         "story-view", "story-delete", "story-compose",
                         "story-compose-video"}

# scenario id -> (file header, test prologue, lines that wait after a tap). Only these screens are wired.
HEADLESS_SCENARIOS = {
    "login": (HEADLESS_HEADER, HEADLESS_PROLOGUE, [
        "    await tester.pump(const Duration(seconds: 1));",
        "    await tester.pump(const Duration(seconds: 1));"]),
    "logout": (HEADLESS_LOGOUT_HEADER, HEADLESS_LOGOUT_PROLOGUE, [
        "    await tester.pumpAndSettle();"]),
    "logout-devices": (HEADLESS_LOGOUT_HEADER, HEADLESS_LOGOUT_PROLOGUE, [
        "    await tester.pumpAndSettle();"]),
    "cancel-upload": (None, None, []),
}


# START_GENERATE_HEADLESS
# purpose: Build the headless widget tests, one Dart file per scenario that has steps for
#   platform "headless". Steps find widgets by the semantics id of a screen widget (enter-text,
#   tap) and read the text from the l10n string named by l10n-key (expect-text; with a
#   semantics-id the text must be inside that widget). Only the
#   login and logout scenarios are wired so far (HEADLESS_SCENARIOS); another scenario is an
#   error. A tap step with by="key" finds the widget by its ValueKey instead of its identifier.
# input: xml: str — path of the validated data file.
# output: dict file name -> Dart source; name is <scenario>_scenario_g_test.dart.
# END_GENERATE_HEADLESS
def generate_headless(xml):
    root = ET.parse(xml).getroot()
    finder = {}
    for screen in root.findall("screen"):
        for w in screen.findall("widget"):
            finder[w.get("semantics-id")] = "%sFinders.%s" % (
                camel(screen.get("id"), upper=True), camel(w.get("id")))
    key_finder = {}
    for screen in root.findall("screen"):
        for w in screen.findall("widget"):
            if w.get("param") and not w.get("key"):
                raise SystemExit("widget %s: param needs a key prefix" % w.get("id"))
            if w.get("key") and not w.get("param"):
                key_finder[w.get("semantics-id")] = "%sFinders.%s" % (
                    camel(screen.get("id"), upper=True), camel(w.get("id") + "-by-key"))
    param_finder = {w.get("semantics-id"): ("%sFinders.%s" % (cls, camel(w.get("id") + "-by-key")),
                                            w.get("param-type") == "int")
                    for cls, w in param_widgets(root)}
    out = {}
    for scn in root.findall("scenario"):
        steps = [st for st in scn.findall("step") if "headless" in st.get("platforms").split()]
        if not steps:
            continue
        if scn.get("id") not in HEADLESS_SCENARIOS and scn.get("id") not in DRIVER_ONLY_SCENARIOS:
            raise SystemExit("headless scenario %s: only %s are wired" % (
                scn.get("id"), " and ".join(sorted(HEADLESS_SCENARIOS))))
        header, prologue, tap_wait = HEADLESS_SCENARIOS.get(scn.get("id"), (None, None, []))
        body = []
        for st in steps:
            sid, act = st.get("semantics-id"), st.get("action")
            if st.get("param") is not None:
                name, int_param = param_finder[sid]
                key_finder[sid] = "%s(%s)" % (name, int(st.get("param")) if int_param else quote(st.get("param")))
            if st.get("by") == "key" and sid not in key_finder:
                raise SystemExit("step %s: widget %s has no key" % (st.get("id"), sid))
            if (act in ("enter-text", "tap", "expect-present") or (act in ("expect-text", "expect-absent") and sid)) and sid not in finder:
                raise SystemExit("step %s: no widget has semantics id %s" % (st.get("id"), sid))
            body.append("    // step %s" % st.get("id"))
            if act == "enter-text":
                body.append("    await tester.enterText(%s, %s);" % (finder[sid], quote(st.get("value"))))
                body.append("    await tester.pump();")
            elif act == "tap":
                fnd = finder[sid]
                if st.get("by") == "key":
                    fnd = key_finder[sid]
                body.append("    await tester.tap(%s);" % fnd)
                body.extend(tap_wait)
            elif act == "expect-present":
                if sid not in finder:
                    raise SystemExit("step %s: no widget has semantics id %s" % (st.get("id"), sid))
                found = key_finder[sid] if st.get("by") == "key" else finder[sid]
                body.append("    expect(%s, findsOneWidget);" % found)
            elif act == "expect-text":
                if st.get("l10n-key"):
                    text = "find.text(L10nEn().%s)" % camel(st.get("l10n-key"))
                elif st.get("value") is not None:
                    text = "find.text(%s)" % quote(st.get("value"))
                else:
                    raise SystemExit("step %s: expect-text needs l10n-key or value" % st.get("id"))
                if sid:
                    text = "find.descendant(of: %s, matching: %s)" % (finder[sid], text)
                body.append("    expect(%s, findsOneWidget);" % text)
            elif act == "long-press" and scn.get("id") in DRIVER_ONLY_SCENARIOS:
                if sid not in finder:
                    raise SystemExit("step %s: no widget has semantics id %s" % (st.get("id"), sid))
            elif act in ("expect-absent", "backend-emit") and scn.get("id") in DRIVER_ONLY_SCENARIOS:
                # run by the generic widget test only; no generated Dart for them
                if act == "backend-emit" and st.get("value") is None:
                    raise SystemExit("step %s: backend-emit needs a value" % st.get("id"))
            elif act in ("wait-sync", "expect-backend-call", "expect-count") and scn.get("id") in DRIVER_ONLY_SCENARIOS:
                # wait-sync: let the scripted backend's next sync answer reach the app;
                # expect-backend-call: value is the recorded call "send:<body>", "react:<event id> <key>"
                # or "redact:<event id>"; expect-count: value is how many widgets carry the semantics id.
                if act == "expect-backend-call" and st.get("value") is None:
                    raise SystemExit("step %s: expect-backend-call needs a value" % st.get("id"))
                if act == "expect-count" and (sid is None or st.get("value") is None):
                    raise SystemExit("step %s: expect-count needs a semantics-id and a value" % st.get("id"))
            elif act == "swipe" and scn.get("id") in DRIVER_ONLY_SCENARIOS:
                # swipe: drag the widget with the semantics id off to the left (a dismiss gesture)
                if sid not in finder:
                    raise SystemExit("step %s: no widget has semantics id %s" % (st.get("id"), sid))
            elif act == "restart-app" and scn.get("id") in DRIVER_ONLY_SCENARIOS:
                # restart-app: the app's widget tree and in-memory state are dropped and the app starts
                # again on what was stored (the fixture's restart)
                pass
            elif act == "exit-app" and scn.get("id") in DRIVER_ONLY_SCENARIOS:
                # exit-app: the platform asks the app to exit; the generic widget test sends the
                # request through the binding and the app's exit hook tears its backend down
                pass
            elif act in ("net-cut", "net-restore") and scn.get("id") in DRIVER_ONLY_SCENARIOS:
                # net-cut/net-restore: the driver cuts and restores A's
                # connection to the homeserver (widget stub holds sync answers
                # and queues own sends; console driver points A at a dead
                # loopback port while B keeps the real server)
                pass
            elif act == "send-as-b" and scn.get("id") in DRIVER_ONLY_SCENARIOS:
                # send-as-b: the peer really sends the value text into the room
                # (console: bc_console send as B; headless: the stub backend
                # delivers it with its next sync answer, held while cut)
                if st.get("value") is None:
                    raise SystemExit("step %s: send-as-b needs a value" % st.get("id"))
            elif act in ("tap-text", "arm-picker", "expect-media", "offline-send") and scn.get("id") in DRIVER_ONLY_SCENARIOS:
                # tap-text: tap the widget showing the text of l10n-key or value (a sheet tile or a text
                # button without a semantics id); arm-picker: value "files:<name>[,<name>]" or
                # "media:<name>[,<name>]" sets what the fake pickers return next; expect-media: the
                # bubbles carrying the semantics id show the media kind of value
                # "<image|sticker|video|file|audio>[|<sha256 of the picture file shown>]"
                if act == "tap-text" and st.get("value") is None and st.get("l10n-key") is None:
                    raise SystemExit("step %s: tap-text needs a value or an l10n-key" % st.get("id"))
                if act == "arm-picker" and st.get("value") is None:
                    raise SystemExit("step %s: arm-picker needs a value" % st.get("id"))
                if act == "expect-media" and (sid is None or st.get("value") is None):
                    raise SystemExit("step %s: expect-media needs a semantics-id and a value" % st.get("id"))
                if act == "offline-send" and st.get("value") is None:
                    raise SystemExit("step %s: %s needs a value (fixture name or path)" % (st.get("id"), act))
            else:
                raise SystemExit("step %s: action %s is not supported headless" % (st.get("id"), act))
        if scn.get("id") in DRIVER_ONLY_SCENARIOS:
            continue
        out["%s_scenario_g_test.dart" % scn.get("id").replace("-", "_")] = (
            header + prologue.replace("SCN", scn.get("id"))
            + "\n".join(body) + "\n    handle.dispose();\n  });\n}\n")
    return out


DEFAULT_STEPS_DIR = os.path.join(ROOT, "tool", "scenario", "generated")
STEP_COLUMNS = ("step", "action", "semantics-id", "assert", "l10n-key",
                "within-semantics-id", "value", "by", "wired")


# START_GENERATE_STEPS
# purpose: Build the scenario step tables, one TSV per scenario and platform.
# input: xml: str — path of the validated data file.
# output: dict file name -> text. Name is <scenario>.<platform>.g.tsv; the first line is
#   a GENERATED notice, the second the column names, then one line per step in file order.
#   wired is yes when a screen widget carries the step's semantics id (and its
#   within-semantics-id when it has one), else no: the runner must report such a
#   step as unwired, not guess it from a frame. Empty when the file has no scenario.
# END_GENERATE_STEPS
def generate_steps(xml):
    root = ET.parse(xml).getroot()
    check_step_params(root)
    wired_ids = {w.get("semantics-id") for s in root.findall("screen") for w in s.findall("widget")}
    out = {}
    for scn in root.findall("scenario"):
        by_platform = {}
        for st in scn.findall("step"):
            ids = [i for i in (st.get("semantics-id"), st.get("within-semantics-id")) if i]
            wired = "yes" if all(i in wired_ids for i in ids) else "no"
            row = [st.get("id"), st.get("action"), st.get("semantics-id") or "-",
                   st.get("assert") or "-", st.get("l10n-key") or "-",
                   st.get("within-semantics-id") or "-", st.get("value") or "-",
                   st.get("by") or "-", wired, st.get("param")]
            for p in st.get("platforms").split():
                by_platform.setdefault(p, []).append(row)
        for p, rows in by_platform.items():
            # the param column is written only for a table that names one; readers go by column name
            columns = STEP_COLUMNS + (("param",) if any(r[-1] for r in rows) else ())
            out["%s.%s.g.tsv" % (scn.get("id"), p)] = (
                "# GENERATED — do not edit, run python3 scripts/gen_schema.py\n"
                + "\t".join(columns) + "\n"
                + "\n".join("\t".join(c or "-" for c in r[:len(columns)]) for r in rows) + "\n")
    return out


# START_GENERATE_IDS_PY
# purpose: Build the Python module the stand scenarios import to find a widget by
#   its semantics id (resource-id on Android, AutomationId on Windows).
# input: xml: str — path of the validated data file.
# output: str — Python source: SEMANTICS_IDS[screen id][widget id] = semantics id.
# END_GENERATE_IDS_PY
def generate_ids_py(xml):
    root = ET.parse(xml).getroot()
    lines = ["# GENERATED — do not edit, run python3 scripts/gen_schema.py", "",
             "SEMANTICS_IDS = {"]
    for screen in root.findall("screen"):
        lines.append("    %r: {" % screen.get("id"))
        for w in screen.findall("widget"):
            lines.append("        %r: %r," % (w.get("id"), w.get("semantics-id")))
        lines.append("    },")
    lines.append("}")
    return "\n".join(lines) + "\n"


DEFAULT_INSPECT = os.path.join(
    ROOT, "lib", "barechat", "features", "generated", "inspect_endpoints.g.dart")

DEFAULT_IDS_RS = os.path.join(ROOT, "native", "barechat_core", "src", "semantics_ids_g.rs")


# START_GENERATE_IDS_RS
# purpose: Build the Rust module the client core reads semantics ids from, so an id the core
#   prints (the hub catalog view) is the schema's, generated, never a literal copied by hand.
# input: xml: str — path of the validated data file.
# output: str — Rust source: one module per screen, one `&str` const per widget.
# END_GENERATE_IDS_RS
def generate_ids_rs(xml):
    root = ET.parse(xml).getroot()
    lines = ["// GENERATED - do not edit, run python3 scripts/gen_schema.py", "//",
             "// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat", "//",
             "// SPDX-License-Identifier: AGPL-3.0-or-later", "",
             "//! Semantics identifiers, one module per screen, as the schema declares them.", ""]
    for screen in root.findall("screen"):
        lines.append("pub mod %s {" % screen.get("id").replace("-", "_"))
        for w in screen.findall("widget"):
            lines.append('    pub const %s: &str = "%s";' % (
                w.get("id").replace("-", "_").upper(), w.get("semantics-id")))
        lines.append("}")
        lines.append("")
    return "\n".join(lines)


# START_INSPECT_DATA
# purpose: Read the port and the endpoint list of the debug inspection server.
# input: xml: str — path of the validated data file.
# output: (int, list[(id, path, method)]) in file order, or None when the data file has no inspection section.
# END_INSPECT_DATA
def inspect_data(xml):
    root = ET.parse(xml).getroot()
    node = root.find("inspect-port")
    if node is None:
        return None
    port = int(node.get("value"))
    eps = [(e.get("id"), e.get("path"), e.get("method")) for e in root.findall("inspect-endpoint")]
    return port, eps


# START_GENERATE_INSPECT_DART
# purpose: Dart constants of the inspection server: port, one path per endpoint, the list.
# input: xml: str — path of the validated data file.
# output: str — Dart source; paths are compile-time constants, usable as switch cases.
# END_GENERATE_INSPECT_DART
def generate_inspect_dart(xml):
    port, eps = inspect_data(xml)
    lines = ["abstract final class InspectEndpoints {", "  static const int port = %d;" % port]
    for ident, path, _ in eps:
        lines.append("  static const String %s = %s;" % (camel(ident), quote(path)))
    lines.append("  static const List<String> all = <String>[")
    for ident, _, _ in eps:
        lines.append("    %s," % camel(ident))
    lines.append("  ];")
    lines.append("}")
    return INSPECT_HEADER + "\n" + "\n".join(lines) + "\n"


# START_GENERATE_INSPECT_PY
# purpose: Python constants of the inspection server for the clients.
# input: xml: str — path of the validated data file.
# output: str — INSPECT_PORT, INSPECT_BASE, one UPPER_SNAKE path constant per endpoint,
#   INSPECT_ENDPOINTS[id] = (path, method).
# END_GENERATE_INSPECT_PY
def generate_inspect_py(xml):
    port, eps = inspect_data(xml)
    lines = ["# GENERATED — do not edit, run python3 scripts/gen_schema.py", "",
             "INSPECT_PORT = %d" % port,
             "INSPECT_BASE = %r" % ("http://127.0.0.1:%d" % port)]
    for ident, path, _ in eps:
        lines.append("INSPECT_%s = %r" % (ident.upper().replace("-", "_"), path))
    lines.append("INSPECT_ENDPOINTS = {")
    for ident, path, method in eps:
        lines.append("    %r: (%r, %r)," % (ident, path, method))
    lines.append("}")
    return "\n".join(lines) + "\n"


# START_MAIN
# purpose: Command-line entry.
# input: argv: list[str] — optional --xml, --xsd, --out.
# output: int — exit code.
# sideEffects: writes the output file.
# END_MAIN
def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--xml", default=DEFAULT_XML)
    ap.add_argument("--xsd", default=DEFAULT_XSD)
    ap.add_argument("--out", default=DEFAULT_OUT)
    ap.add_argument("--finders-out", default=DEFAULT_FINDERS)
    ap.add_argument("--headless-dir", default=None,
                    help="directory for the headless widget tests (default test/barechat/generated "
                         "when --xml and --out are the defaults; otherwise none are written)")
    ap.add_argument("--steps-dir", default=None,
                    help="directory for the scenario step tables (default tool/scenario/generated "
                         "when --xml and --out are the defaults; otherwise none are written)")
    ap.add_argument("--inspect-out", default=None,
                    help="Dart file for the inspection endpoints (default lib/barechat/features/generated/"
                         "inspect_endpoints.g.dart when --xml and --out are the defaults; otherwise none)")
    ap.add_argument("--ids-rs-out", default=None,
                    help="Rust file for the semantics ids the core reads (default "
                         "native/barechat_core/src/semantics_ids_g.rs when --xml and --out are the "
                         "defaults; otherwise none)")
    args = ap.parse_args(argv[1:])
    inspect_out = args.inspect_out or (DEFAULT_INSPECT if args.xml == DEFAULT_XML and args.out == DEFAULT_OUT else None)
    ids_rs_out = args.ids_rs_out or (DEFAULT_IDS_RS if args.xml == DEFAULT_XML and args.out == DEFAULT_OUT else None)
    steps_dir = args.steps_dir or (DEFAULT_STEPS_DIR if args.xml == DEFAULT_XML and args.out == DEFAULT_OUT else None)
    headless_dir = args.headless_dir or (DEFAULT_HEADLESS_DIR if args.xml == DEFAULT_XML and args.out == DEFAULT_OUT else None)
    code, line = check_schema_xsd.validate(args.xml, args.xsd)
    if code != 0:
        print(line, file=sys.stderr)
        return 1
    if headless_dir:
        os.makedirs(headless_dir, exist_ok=True)
        for name, text in generate_headless(args.xml).items():
            with open(os.path.join(headless_dir, name), "w", encoding="utf-8") as fh:
                fh.write(text)
    for path, text in (
        (args.out, generate(args.xml)),
        (args.finders_out, generate_finders(args.xml)),
    ):
        os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(text)
    has_inspect = inspect_data(args.xml) is not None
    if inspect_out and has_inspect:
        os.makedirs(os.path.dirname(os.path.abspath(inspect_out)), exist_ok=True)
        with open(inspect_out, "w", encoding="utf-8") as fh:
            fh.write(generate_inspect_dart(args.xml))
    if steps_dir:
        os.makedirs(steps_dir, exist_ok=True)
        tables = generate_steps(args.xml)
        tables["ids_g.py"] = generate_ids_py(args.xml)
        if has_inspect:
            tables["inspect_g.py"] = generate_inspect_py(args.xml)
        for name, text in tables.items():
            with open(os.path.join(steps_dir, name), "w", encoding="utf-8") as fh:
                fh.write(text)
    if ids_rs_out:
        os.makedirs(os.path.dirname(os.path.abspath(ids_rs_out)), exist_ok=True)
        with open(ids_rs_out, "w", encoding="utf-8") as fh:
            fh.write(generate_ids_rs(args.xml))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
