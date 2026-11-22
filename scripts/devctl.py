#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Host-side driver for BareChat's debug-only introspection hooks.

Companion to lib/barechat/features/dev_diagnostics.dart and
lib/config/build_info.dart.

Observation never mutates: `state`, `build-id`, `log`, `shot` and `tree` only
read. The one command that changes anything is `tap`, and it does so the same
way a user would -- by pressing what is on screen. Nothing here writes the
app's files behind its back, which is the failure mode that fabricated a
non-existent theme bug (see HANDOFF.md).

Why it exists
-------------
An Android device-verification pass (2026-08-25) lost a long stretch to two
things this script removes:

* debugging a stale APK, discovered only by eye from outdated on-screen copy
  -> ``devctl.py build-id`` answers "is the binary on the device the one I
  just built?" in one line;
* answering each question by editing a ``print``, rebuilding, reinstalling and
  grepping logcat -> ``devctl.py state`` dumps the app's live state on demand,
  with no rebuild.

Typical use
-----------
::

    # stamp a build so it can identify itself later
    flutter build apk --debug $(python3 scripts/devctl.py build-args)

    python3 scripts/devctl.py build-id           # what is installed/running
    python3 scripts/devctl.py state              # full live state dump
    python3 scripts/devctl.py state -s theme     # just one section
    python3 scripts/devctl.py log                # follow structured logs
    python3 scripts/devctl.py shot out.png       # screenshot + matching state
    python3 scripts/devctl.py tree -f Theme      # what is on screen, with bounds
    python3 scripts/devctl.py tap "Always dark"  # drive the UI by label, not coordinates
    python3 scripts/devctl.py tap-id 34 tap      # ...or by node id, exactly
    python3 scripts/devctl.py set-text 12 "hunter2"  # fill a field by node id

`tree`/`tap` read Flutter's own semantics tree, so they survive rotation and
re-layout in a way hardcoded coordinates do not. `tap` is how app state should
be changed during a device pass -- through the UI, like a user -- as opposed to
editing the app's files from outside, which corrupts what you are measuring.

`tap-id` and `set-text` are the id-addressed pair, and they exist because
`activate`/`tap` match by label substring with a smallest-area tiebreak: on a
login screen that tiebreak picks the password-visibility toggle (72x72) over
the password field (600x84), which looks like a successful tap while focusing
the wrong node. Both take the id -- and, for `tap-id`, the exact
`SemanticsAction` name -- from what `find` already reported, and both report
an explicit error rather than going quiet when the id is stale or the node does
not offer the action.

Targets
-------
``--target android`` (default) drives the device over ``adb``/``run-as``.
``--target linux`` reads the same files from the local desktop build's own
documents directory.
"""

from __future__ import annotations

import argparse
import datetime
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import devctl_vmservice as vmservice  # noqa: E402

PACKAGE = "im.barechat"
ANDROID_APP_DIR = f"/data/user/0/{PACKAGE}/app_flutter"
REQUEST_NAME = "devctl.req"
STATE_NAME = "devctl.state.json"
LOG_TAG = "BARECHAT_DBG"
REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent


class DevCtlError(RuntimeError):
    """A failure the user can act on, reported without a traceback."""


# ---------------------------------------------------------------- transports


class AndroidTarget:
    """Reaches the app's files on a connected device via adb + run-as."""

    name = "android"

    def __init__(self, serial: str | None):
        if not shutil.which("adb"):
            raise DevCtlError("adb not found on PATH")
        self.serial = serial or self._auto_serial()

    @staticmethod
    def _auto_serial() -> str:
        out = subprocess.run(
            ["adb", "devices"], capture_output=True, text=True, check=False
        ).stdout
        serials = [
            line.split()[0]
            for line in out.splitlines()[1:]
            if line.strip() and line.split()[-1] == "device"
        ]
        if not serials:
            raise DevCtlError(
                "no adb device is ready (check `adb devices`; a VM may still be booting)"
            )
        if len(serials) > 1:
            raise DevCtlError(
                "multiple devices attached, pass --serial: " + ", ".join(serials)
            )
        return serials[0]

    def _adb(self, *args: str, check: bool = True) -> subprocess.CompletedProcess:
        proc = subprocess.run(
            ["adb", "-s", self.serial, *args],
            capture_output=True,
            text=True,
            check=False,
        )
        if check and proc.returncode != 0:
            raise DevCtlError(
                f"adb {' '.join(args)} failed: {proc.stderr.strip() or proc.stdout.strip()}"
            )
        return proc

    def _run_as(self, *args: str, check: bool = True) -> subprocess.CompletedProcess:
        return self._adb("shell", "run-as", PACKAGE, *args, check=check)

    def touch_request(self) -> None:
        # `touch` only -- no argument passing, so device-side shell quoting
        # (which has bitten this workflow before) never enters the picture.
        self._run_as("touch", f"{ANDROID_APP_DIR}/{REQUEST_NAME}")

    def read_state(self) -> str | None:
        proc = self._run_as(
            "cat", f"{ANDROID_APP_DIR}/{STATE_NAME}", check=False
        )
        if proc.returncode != 0:
            return None
        return proc.stdout

    def is_running(self) -> bool:
        return bool(self._adb("shell", "pidof", PACKAGE, check=False).stdout.strip())

    def ui_tree(self) -> str:
        """Raw accessibility-tree XML for whatever is on screen."""
        self._adb("shell", "uiautomator", "dump", "/sdcard/devctl_ui.xml")
        return self._adb("shell", "cat", "/sdcard/devctl_ui.xml").stdout

    def tap(self, x: int, y: int) -> None:
        self._adb("shell", "input", "tap", str(x), str(y))

    def logcat(self, follow: bool) -> int:
        args = ["-s", self.serial, "logcat"]
        if not follow:
            args.append("-d")
        proc = subprocess.Popen(
            ["adb", *args], stdout=subprocess.PIPE, text=True
        )
        assert proc.stdout is not None
        try:
            for line in proc.stdout:
                if LOG_TAG in line:
                    sys.stdout.write(line)
                    sys.stdout.flush()
        except KeyboardInterrupt:
            pass
        finally:
            proc.terminate()
        return 0

    def screenshot(self, dest: pathlib.Path) -> None:
        remote = "/sdcard/devctl_shot.png"
        self._adb("shell", "screencap", "-p", remote)
        self._adb("pull", remote, str(dest))
        self._adb("shell", "rm", "-f", remote, check=False)


class LinuxTarget:
    """Reaches a local desktop build's files directly."""

    name = "linux"

    def __init__(self, app_dir: str | None):
        if app_dir:
            self.dir = pathlib.Path(app_dir)
        else:
            base = os.environ.get("XDG_DATA_HOME") or os.path.expanduser("~/.local/share")
            self.dir = pathlib.Path(base) / PACKAGE
        if not self.dir.exists():
            raise DevCtlError(
                f"documents dir not found: {self.dir}\n"
                "pass --app-dir if the Linux build stores state elsewhere "
                "(the app logs its real path in the devctl 'watching' line)"
            )

    def touch_request(self) -> None:
        (self.dir / REQUEST_NAME).touch()

    def read_state(self) -> str | None:
        path = self.dir / STATE_NAME
        return path.read_text() if path.exists() else None

    def is_running(self) -> bool:
        return (
            subprocess.run(
                ["pgrep", "-f", "barechat"], capture_output=True, check=False
            ).returncode
            == 0
        )

    def logcat(self, follow: bool) -> int:
        raise DevCtlError(
            "the linux target has no log stream of its own -- run the app with its "
            f"stdout captured and grep for {LOG_TAG}"
        )

    def screenshot(self, dest: pathlib.Path) -> None:
        if not shutil.which("import"):
            raise DevCtlError("ImageMagick `import` not found; cannot screenshot")
        subprocess.run(
            ["import", "-window", "root", str(dest)], check=True
        )


def make_target(args: argparse.Namespace):
    if args.target == "android":
        return AndroidTarget(args.serial)
    return LinuxTarget(args.app_dir)


# ----------------------------------------------------------------- commands


def resolve_vm_service_uri(raw: str) -> str:
    """Accept a literal VM Service URI, or a path to a captured launch log
    (e.g. `flutter run > out.log`) to grep it from -- see
    devctl_vmservice.find_uri_in_text for why a log is needed at all: the
    URI carries a random auth token that only appears in that stdout line.
    """
    if raw.startswith("http://") or raw.startswith("https://") or raw.startswith("ws://"):
        return raw
    path = pathlib.Path(raw)
    if not path.exists():
        raise DevCtlError(f"--vm-service: not a URI and not a file: {raw!r}")
    found = vmservice.discover_uri_from_pid_log(str(path))
    if not found:
        raise DevCtlError(
            f"--vm-service: no VM Service URI found in {raw!r} "
            "(expected a line like 'A Dart VM Service on <platform> is "
            "available at: http://...')"
        )
    return found


def fetch_state_via_vmservice(vm_service_raw: str, timeout: float) -> dict:
    uri = vmservice.http_to_ws(resolve_vm_service_uri(vm_service_raw))
    try:
        return vmservice.call(uri, "ext.barechat.state", {}, timeout=timeout)
    except vmservice.VmServiceError as e:
        raise DevCtlError(str(e)) from e


def fetch_state(target, args) -> dict:
    """Request a fresh dump and wait until the app actually produces one.

    If ``--vm-service`` was given, this goes straight over the Dart VM
    Service (see devctl_vmservice.py) instead of the file-poll protocol --
    synchronous, no 500ms poll latency, and it works even where the target's
    documents directory can't be located.

    Otherwise, freshness is decided by watching ``capturedAt`` change rather
    than by trusting a fixed sleep, so a slow device yields a late-but-correct
    answer instead of a stale one that looks fine.
    """
    if getattr(args, "vm_service", None):
        return fetch_state_via_vmservice(args.vm_service, args.timeout)
    timeout = args.timeout
    before_raw = target.read_state()
    before_stamp = None
    if before_raw:
        try:
            before_stamp = json.loads(before_raw).get("capturedAt")
        except json.JSONDecodeError:
            pass

    target.touch_request()

    deadline = time.time() + timeout
    while time.time() < deadline:
        raw = target.read_state()
        if raw:
            try:
                parsed = json.loads(raw)
            except json.JSONDecodeError:
                time.sleep(0.25)
                continue
            if parsed.get("capturedAt") != before_stamp:
                return parsed
        time.sleep(0.25)

    running = target.is_running()
    raise DevCtlError(
        "no fresh state dump within %.0fs.\n"
        "  app running: %s\n"
        "  Likely causes: this is a release build (the hook is debug-only), "
        "or the build predates dev_diagnostics.dart." % (timeout, running)
    )


def cmd_state(target, args) -> int:
    state = fetch_state(target, args)
    if args.section:
        missing = [s for s in args.section if s not in state]
        if missing:
            raise DevCtlError(
                f"no such section(s): {', '.join(missing)}. "
                f"available: {', '.join(k for k in state if isinstance(state[k], dict))}"
            )
        state = {s: state[s] for s in args.section}
    print(json.dumps(state, indent=2, ensure_ascii=False))
    return 0


# START_BUILD_ID
# purpose: Device provenance without run-as. The old flow required the debug-only
#   devctl state file (read via run-as). On release builds that path is
#   unreachable. This fallback reads the installed package itself:
#   `pm path` -> sha256 of the on-device base.apk, plus versionName/versionCode
#   from `dumpsys package` (both readable without run-as). When the host state
#   is available it still compares the buildId stamp; otherwise it returns the
#   on-device APK identity and only flags unknown when that too cannot be read.
# input: args.serial (android), --apk-sha256/--apk-path (expected file to
#   compare against; when not given only the on-device identity is shown).
# output: stdout "<pkg> @ <buildId|unknown> apk_sha256=<sha> versionName=<v>
#   versionCode=<n>"; stderr warning/FAIL when the expected sha mismatches.
#   code 0 match or no expected sha given, 2 sha mismatch or unreadable,
#   3 buildId mismatch (debug path only). The scenario's build_provenance step
#   depends on this shape.
# END_BUILD_ID
def _installed_apk_info(target) -> tuple[str, str, str]:
    """Return (apk_path, sha256, dumpsys_version_line) of the installed package on-device, without run-as.

    apk_path is from `pm path`, sha256 from `sha256sum <that path>` (both
    readable on release), version comes from `dumpsys package`. Any piece
    that cannot be read is "".
    """
    pkg_path = ""
    sha = ""
    ver_line = ""
    try:
        out = target._adb("shell", "pm", "path", PACKAGE, check=False).stdout.strip()
        if out:
            first = out.splitlines()[0]
            pkg_path = first.replace("package:", "").strip()
            if pkg_path:
                sha_out = target._adb("shell", "sha256sum", pkg_path, check=False).stdout.strip()
                if sha_out:
                    sha = sha_out.split()[0]
    except Exception:
        pass
    try:
        dump = target._adb("shell", "dumpsys", "package", PACKAGE, check=False).stdout
        for ln in dump.splitlines():
            s = ln.strip()
            if s.startswith("versionName=") or s.startswith("versionCode="):
                ver_line = (ver_line + " " + s).strip() if ver_line else s
            if "versionName=" in s and "versionCode=" in s:
                ver_line = s.strip()
                break
    except Exception:
        pass
    return pkg_path, sha, ver_line


def _expected_apk_sha(args) -> str:
    exp = getattr(args, "apk_sha256", None) or getattr(args, "apk_path", None) and ""
    if getattr(args, "apk_sha256", None):
        return str(args.apk_sha256).strip().lower()
    apk = getattr(args, "apk_path", None)
    if apk:
        p = pathlib.Path(apk)
        if p.is_file():
            import hashlib as _hl
            return _hl.sha256(p.read_bytes()).hexdigest().lower()
    env = os.environ.get("APK_SHA256", "").strip().lower()
    apk_env = os.environ.get("APK_PATH", "").strip()
    if env:
        return env
    if apk_env:
        try:
            p = pathlib.Path(apk_env)
            if p.is_file():
                import hashlib as _hl2
                return _hl2.sha256(p.read_bytes()).hexdigest().lower()
        except Exception:
            pass
    return ""


def cmd_build_id(target, args) -> int:
    pkg_path, apk_sha, ver_line = "", "", ""
    if target is not None and target.name == "android":
        pkg_path, apk_sha, ver_line = _installed_apk_info(target)
    # Try the debug/introspection path first when possible (VM Service or run-as file).
    # On release without --vm-service this raises, so fall through to the apk-identity fallback.
    build_id = "unknown"
    state_err = None
    try:
        state = fetch_state(target, args) if (target is not None or getattr(args, "vm_service", None)) else None
        if state is not None:
            build_id = state.get("buildId", "unknown")
    except DevCtlError as e:
        state_err = str(e)
        # keep build_id == "unknown" and continue to apk fallback
        pass
    # Identity line always emitted (apk sha + package version), even when buildId is known.
    id_parts = [f"{PACKAGE} @ {build_id}"]
    if apk_sha:
        id_parts.append(f"apk_sha256={apk_sha}")
    if ver_line:
        id_parts.append(ver_line)
    if pkg_path:
        id_parts.append(f"apk_path={pkg_path}")
    print(" ".join(id_parts))
    # When an expected APK sha is given (scenario / explicit flag), enforce it — works on release.
    expected = _expected_apk_sha(args)
    if expected:
        got = (apk_sha or "").lower()
        if not got:
            print(f"  FAIL: cannot read installed APK sha to compare with expected {expected[:12]}", file=sys.stderr)
            return 2
        if got != expected.lower():
            print(f"  FAIL: installed APK sha256 {got[:12]} does not match expected {expected[:12]}", file=sys.stderr)
            return 2
        print(f"  OK: installed APK matches expected sha256 {expected[:12]}", file=sys.stderr)
        if build_id != "unknown":
            device_rev = build_id.split("@")[0]
            local_rev = current_build_id().split("@")[0]
            if device_rev != local_rev:
                print(
                    f"  WARNING: device build ({device_rev}) does not match "
                    f"the working tree ({local_rev}) -- a device result from this "
                    f"binary does not describe the current source.",
                    file=sys.stderr,
                )
                return 3
        return 0
    # No expected sha: original debug behaviour.
    if build_id == "unknown":
        if apk_sha:
            print(
                f"  NOTE: installed APK sha256 {apk_sha[:12]} version {ver_line or '?'} "
                f"(no buildId stamp; compare --apk-sha256 to enforce provenance)",
                file=sys.stderr,
            )
            # Release without stamp but with readable apk identity is not a failure
            # when no expected sha was demanded; caller (scenario) enforces when needed.
            if state_err and "run-as" in state_err:
                pass
            return 0
        print(
            "  WARNING: this build carries no provenance stamp -- rebuild with\n"
            "  `flutter build apk --debug $(python3 scripts/devctl.py build-args)`\n"
            "  before trusting any device result from it.",
            file=sys.stderr,
        )
        return 2
    device_rev = build_id.split("@")[0]
    local_rev = current_build_id().split("@")[0]
    if device_rev != local_rev:
        print(
            f"  WARNING: device build ({device_rev}) does not match "
            f"the working tree ({local_rev}) -- a device result from this "
            f"binary does not describe the current source.",
            file=sys.stderr,
        )
        return 3
    if device_rev.endswith("+dirty"):
        print(
            "  NOTE: built from a dirty tree; the stamp names a commit the "
            "binary does not exactly match.",
            file=sys.stderr,
        )
    return 0


def cmd_log(target, args) -> int:
    return target.logcat(follow=args.follow)


def verify_frame(dest: pathlib.Path, args) -> int:
    """Run the frame-content gate on a frame this script just captured.

    A `screencap` of a secure screen, a screen that had not finished painting,
    or a surface covered by something else all produce a file that looks like
    a screenshot and is not one. The gate rejects those; running it here means
    a rejected frame fails the command that produced it, rather than being
    filed as evidence and read as a real screen later.

    `--no-verify-frame` exists for the case where the empty frame IS the
    subject: the recents-preview negative control is a screen that is
    supposed to be unreadable, and the gate would reject it for the very
    reason it is being captured.
    """
    if getattr(args, "no_verify_frame", False):
        print("frame gate skipped by --no-verify-frame", file=sys.stderr)
        return 0
    if not dest.exists():
        print(f"frame gate: {dest} was not written", file=sys.stderr)
        return 1
    sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
    try:
        from check_frame_content import FrameError, measure
    except ImportError as err:
        print(f"frame gate unavailable: {err}", file=sys.stderr)
        return 1
    try:
        m = measure(dest)
    except (FrameError, OSError) as err:
        print(f"frame gate: {dest.name} unreadable: {err}", file=sys.stderr)
        return 1
    reason = m.why_rejected()
    if reason:
        print(f"frame gate REJECTED {dest.name}: {reason}", file=sys.stderr)
        return 1
    print(
        f"frame gate ok {dest.name}: {m.width}x{m.height} luma={m.luma:.3f} "
        f"ink={m.ink:.3f} colors={m.colors} fp={m.fingerprint}",
        file=sys.stderr,
    )
    return 0


def cmd_shot(target, args) -> int:
    dest = pathlib.Path(args.output)
    target.screenshot(dest)
    state_path = dest.with_suffix(".state.json")
    try:
        state = fetch_state(target, args)
        state_path.write_text(json.dumps(state, indent=2, ensure_ascii=False))
        print(f"{dest}\n{state_path}")
    except DevCtlError as err:
        # A screenshot without state is still worth having -- say so plainly
        # rather than discarding it.
        print(f"{dest}\n(no state captured: {err})", file=sys.stderr)
        return 1
    return verify_frame(dest, args)


ELEMENT_RE = re.compile(
    r'content-desc="([^"]*)"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"'
)


def ui_elements(target, pattern: str | None = None) -> list[tuple]:
    """Elements from the accessibility tree as (area, x1, y1, x2, y2, desc).

    Flutter does expose its semantics tree to uiautomator, so this works on
    BareChat's own screens and is a far better signal than reading pixels.
    """
    if not hasattr(target, "ui_tree"):
        raise DevCtlError(f"the {target.name} target cannot read a UI tree")
    out = []
    for m in ELEMENT_RE.finditer(target.ui_tree()):
        desc = m.group(1)
        if not desc:
            continue
        if pattern and pattern.lower() not in desc.lower():
            continue
        x1, y1, x2, y2 = map(int, m.groups()[1:])
        area = (x2 - x1) * (y2 - y1)
        if area > 0:
            out.append((area, x1, y1, x2, y2, desc))
    return out


def cmd_tree(target, args) -> int:
    els = ui_elements(target, args.filter)
    if not els:
        raise DevCtlError("no matching elements on screen")
    for area, x1, y1, x2, y2, desc in sorted(els, key=lambda e: (e[2], e[1])):
        flat = desc.replace("&#10;", " / ")
        print(f"  [{x1},{y1}][{x2},{y2}]  {flat}")
    return 0


def _tap_miss(target, args) -> str:
    """Explain a `tap` that matched nothing.

    `tap` matches against the uiautomator content-desc strings, while `find`
    and `tap-id` read Flutter's own semantics tree over the VM Service. The
    two disagree often enough to waste a pass: a label can be plainly visible
    in `find` output and still be untappable, because it never made it into
    the accessibility dump. Say so instead of "nothing matches".
    """
    base = f"nothing on screen matches {args.pattern!r}"
    uri = getattr(args, "vm_service", None)
    if not uri:
        return base + " (no --vm-service given, cannot cross-check the Flutter tree)"
    try:
        uri = _require_vm_service(args)
    except Exception as e:  # noqa: BLE001 - diagnosis must not mask the error
        return f"{base} (Flutter-tree cross-check unavailable: {e})"
    try:
        result = vmservice.call(uri, "ext.barechat.semantics", {}, timeout=args.timeout)
    except Exception as e:  # noqa: BLE001 - diagnosis must not mask the error
        return f"{base} (Flutter-tree cross-check failed: {e})"
    pat = args.pattern.lower()
    near = [n for n in result.get("nodes", []) if pat in str(n.get("label", "")).lower()]
    if near:
        ids = ", ".join(f'id={n.get("id", "?")} {n.get("label")!r}' for n in near[:6])
        return (
            f"{base}, but the Flutter semantics tree DOES have it: {ids}. "
            f"`tap` reads the uiautomator dump and cannot reach those nodes; "
            f"use `tap-id <id> tap` instead."
        )
    return base + ", and the Flutter semantics tree does not have it either"


def cmd_tap(target, args) -> int:
    els = ui_elements(target, args.pattern)
    if not els:
        raise DevCtlError(_tap_miss(target, args))
    # Smallest area wins: a substring usually also matches an ancestor that
    # spans the whole screen, and tapping that hits the wrong thing.
    area, x1, y1, x2, y2, desc = min(els, key=lambda e: e[0])
    cx, cy = (x1 + x2) // 2, (y1 + y2) // 2
    flat = desc.replace("&#10;", " / ")
    if args.dry_run:
        print(f"  would tap {cx},{cy}  <- {flat}")
        return 0
    target.tap(cx, cy)
    print(f"  tapped {cx},{cy}  <- {flat}")
    return 0


def _require_vm_service(args) -> str:
    if not getattr(args, "vm_service", None):
        raise DevCtlError(
            "this command needs --vm-service <uri-or-log-file> "
            "(see `python3 scripts/devctl.py --help` for how to get the URI)"
        )
    return vmservice.http_to_ws(resolve_vm_service_uri(args.vm_service))


def cmd_find(target, args) -> int:
    """Platform-uniform equivalent of `tree`, over the VM Service instead of
    uiautomator -- works on Linux/Windows/macOS as well as Android, because
    it reads Flutter's own semantics tree from inside the running isolate
    rather than an OS accessibility dump.
    """
    ws_uri = _require_vm_service(args)
    try:
        result = vmservice.call(ws_uri, "ext.barechat.semantics", {}, timeout=args.timeout)
    except vmservice.VmServiceError as e:
        raise DevCtlError(str(e)) from e
    nodes = result.get("nodes", [])
    if args.filter:
        pat = args.filter.lower()
        nodes = [n for n in nodes if pat in n.get("label", "").lower()]
    if not nodes:
        raise DevCtlError("no matching semantics nodes on screen")
    for n in sorted(nodes, key=lambda n: (n["rect"][1], n["rect"][0])):
        x1, y1, x2, y2 = n["rect"]
        value = f'  value={n["value"]!r}' if "value" in n else ""
        acts = ",".join(n["actions"]) or "-"
        print(f'  id={n.get("id", "?")}  [{x1:.0f},{y1:.0f}][{x2:.0f},{y2:.0f}] {n["label"]!r}{value}  actions={acts}')
    return 0


def cmd_activate(target, args) -> int:
    """Platform-uniform equivalent of `tap`, over the VM Service: finds the
    semantics node whose label matches and invokes its own tap/longPress
    action directly (SemanticsOwner.performAction) -- no coordinates, no
    window-system input synthesis, works headless with no X/Wayland input
    tool installed at all.
    """
    ws_uri = _require_vm_service(args)
    if args.dry_run:
        return cmd_find(
            target,
            argparse.Namespace(filter=args.pattern, timeout=args.timeout, vm_service=args.vm_service),
        )
    try:
        result = vmservice.call(
            ws_uri, "ext.barechat.activate", {"label": args.pattern}, timeout=args.timeout
        )
    except vmservice.VmServiceError as e:
        raise DevCtlError(str(e)) from e
    print(f'  activated {result["activated"]!r} via {result["action"]}  (buildId={result["buildId"]})')
    return 0


def cmd_scroll(target, args) -> int:
    """Coordinate-free scroll: drives a scrollable semantics node BY ID via
    `SemanticsOwner.performAction(id, SemanticsAction.<action>)`. The id AND
    the action name both come from `find`/`ui_snapshot.py`'s PARTIAL-capture
    report (a node's `actions` list literally reads "scrollUp,scrollDown", ...)
    -- never from a coordinate, and never from a guessed "up the page"/"down
    the page" direction. That guess would be wrong on a reversed/bottom-up
    list: Flutter names scrollUp/scrollDown after the GESTURE, and which one
    reveals further content depends on the scrollable's axis direction (see
    dev_vmservice.dart's ext.barechat.scroll for the full explanation). Tab-
    navigation and coordinate clicking are both unreliable for reaching
    content Flutter never built because it was below the fold; this is not.
    """
    ws_uri = _require_vm_service(args)
    try:
        result = vmservice.call(
            ws_uri, "ext.barechat.scroll",
            {"id": str(args.id), "action": args.action},
            timeout=args.timeout,
        )
    except vmservice.VmServiceError as e:
        raise DevCtlError(str(e)) from e
    if result.get("scrolled"):
        print(f'  scrolled node {result["id"]} ({result["label"]!r}) via {result["action"]}: '
              f'{result["scrollPositionBefore"]} -> {result["scrollPositionAfter"]}')
    else:
        reason = result.get("reason", "unknown")
        print(f'  NOT scrolled (reason={reason}): {result.get("message", result)}')
    return 0


def cmd_set_text(target, args) -> int:
    """Set a node's text BY ID via `ext.barechat.setText` -- the
    SemanticsAction.setText equivalent of `scroll`, for text fields.

    The id comes from `find`/a captured snapshot, never from a label match and
    never from a coordinate: on a login screen a substring or smallest-area
    pick selects the password-visibility toggle (72x72) instead of the
    password field (600x84), and the resulting tap looks successful while
    focusing the wrong node.
    """
    ws_uri = _require_vm_service(args)
    try:
        result = vmservice.call(
            ws_uri,
            "ext.barechat.setText",
            {"id": str(args.id), "text": args.text},
            timeout=args.timeout,
        )
    except vmservice.VmServiceError as e:
        raise DevCtlError(str(e)) from e
    print(f'  setText node {result["id"]} ({result["label"]!r}): '
          f'{result["setText"]!r}  (buildId={result["buildId"]})')
    return 0


def cmd_tap_id(target, args) -> int:
    """Invoke a semantics action on a node BY ID via `ext.barechat.tap`.

    Like `scroll`, it takes BOTH the id and the exact `SemanticsAction` name
    and never guesses one: a wrong name, a stale id, or a node that does not
    offer the action all come back as an explicit error carrying what the node
    actually offers, rather than as a silent no-op that reads as success.
    """
    ws_uri = _require_vm_service(args)
    try:
        result = vmservice.call(
            ws_uri,
            "ext.barechat.tap",
            {"id": str(args.id), "action": args.action},
            timeout=args.timeout,
        )
    except vmservice.VmServiceError as e:
        raise DevCtlError(str(e)) from e
    print(f'  tapped node {result["id"]} ({result["label"]!r}) via '
          f'{result["action"]}  (buildId={result["buildId"]})')
    return 0


def cmd_seek(target, args) -> int:
    """Seek the mounted media player (video or audio) by fraction or absolute
    position, via `ext.barechat.seek`.

    Exists because the player chrome cannot be driven by coordinates: the
    fullscreen video controls auto-hide after a few seconds (so an
    `adb input swipe` on the seek bar lands on an IgnorePointer'd widget),
    and the voice-message bar is an 80 px GestureDetector whose only semantics
    action is `tap` at an unaddressable local offset. The only deterministic
    way to seek is to call the controller's own API from inside the isolate.
    """
    ws_uri = _require_vm_service(args)
    params: dict[str, str] = {"kind": args.kind}
    if args.fraction is not None:
        params["fraction"] = str(args.fraction)
    elif args.position_ms is not None:
        params["positionMs"] = str(args.position_ms)
    else:
        raise DevCtlError("one of --fraction or --position-ms is required")
    try:
        result = vmservice.call(
            ws_uri, "ext.barechat.seek", params, timeout=args.timeout
        )
    except vmservice.VmServiceError as e:
        raise DevCtlError(str(e)) from e
    before = result.get("positionBeforeMs")
    after = result.get("positionAfterMs")
    total = result.get("durationMs")
    print(
        f'  seeked {result["kind"]} player: {before}ms -> {after}ms '
        f'(duration={total}ms)  (buildId={result["buildId"]})'
    )
    return 0


def current_build_id() -> str:
    """`<short-sha>[+dirty]@<iso8601>` describing the working tree right now.

    Deliberately whitespace-free: this string is consumed as
    ``flutter build ... $(devctl.py build-args)``, and an unquoted space would
    split the --dart-define into two arguments and silently drop the stamp.
    """
    def git(*a: str) -> str:
        return subprocess.run(
            ["git", "-C", str(REPO_ROOT), *a],
            capture_output=True,
            text=True,
            check=False,
        ).stdout.strip()

    sha = git("rev-parse", "--short", "HEAD") or "nogit"
    if git("status", "--porcelain"):
        sha += "+dirty"
    stamp = datetime.datetime.now().replace(microsecond=0).isoformat()
    return f"{sha}@{stamp}"


def cmd_build_args(target, args) -> int:
    print(f"--dart-define=BARECHAT_BUILD_ID={current_build_id()}")
    return 0


# -------------------------------------------------------------------- entry


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        prog="devctl.py",
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument(
        "--target", choices=["android", "linux"], default="android"
    )
    parser.add_argument("--serial", help="adb device serial (android target)")
    parser.add_argument("--app-dir", help="documents dir override (linux target)")
    parser.add_argument(
        "--timeout", type=float, default=8.0, help="seconds to wait for a dump"
    )
    parser.add_argument(
        "--vm-service",
        metavar="URI_OR_LOGFILE",
        help=(
            "Dart VM Service URI (e.g. ws://127.0.0.1:PORT/TOKEN=/ws or the "
            "http:// form flutter run prints), or a path to a file that "
            "captured `flutter run`'s stdout (the URI is grepped out of the "
            "'A Dart VM Service on <platform> is available at: ...' line). "
            "Required for `find`/`activate`; when given, also makes "
            "`state`/`build-id`/`shot` read over the VM Service instead of "
            "the file-poll protocol -- platform-uniform, no adb/uiautomator, "
            "works under Xvfb and headless Wayland with no input tool "
            "installed at all. On desktop this URI is on stdout at launch; "
            "on Android it needs `adb forward tcp:PORT tcp:PORT` first "
            "(unverified by this project -- see HANDOFF.md)."
        ),
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_state = sub.add_parser("state", help="dump the app's live state as JSON")
    p_state.add_argument(
        "-s", "--section", action="append", help="limit to a section (repeatable)"
    )
    p_state.set_defaults(func=cmd_state)

    p_build = sub.add_parser("build-id", help="what build is running on the target")
    p_build.add_argument("--apk-sha256", help="expected installed APK sha256 (release provenance)")
    p_build.add_argument("--apk-path", help="path to expected APK file; its sha256 is compared with the installed one")
    p_build.set_defaults(func=cmd_build_id)

    p_log = sub.add_parser("log", help=f"show {LOG_TAG} structured log lines")
    p_log.add_argument("-f", "--follow", action="store_true", help="stream live")
    p_log.set_defaults(func=cmd_log)

    p_shot = sub.add_parser("shot", help="screenshot plus a matching state dump")
    p_shot.add_argument("output", nargs="?", default="devctl-shot.png")
    p_shot.add_argument(
        "--no-verify-frame",
        action="store_true",
        help=(
            "skip the frame-content gate; for the negative control whose "
            "subject IS an unreadable frame (recents preview)"
        ),
    )
    p_shot.set_defaults(func=cmd_shot)

    p_tree = sub.add_parser(
        "tree", help="list on-screen elements (accessibility tree) with bounds"
    )
    p_tree.add_argument("-f", "--filter", help="only elements whose label contains this")
    p_tree.set_defaults(func=cmd_tree)

    p_tap = sub.add_parser(
        "tap", help="tap the smallest on-screen element matching a label substring"
    )
    p_tap.add_argument("pattern")
    p_tap.add_argument("-n", "--dry-run", action="store_true")
    p_tap.set_defaults(func=cmd_tap)

    p_args = sub.add_parser(
        "build-args", help="print the --dart-define flag that stamps a build"
    )
    p_args.set_defaults(func=cmd_build_args)

    p_find = sub.add_parser(
        "find",
        help="list on-screen elements via the Dart VM Service (platform-uniform; needs --vm-service)",
    )
    p_find.add_argument("-f", "--filter", help="only elements whose label contains this")
    p_find.set_defaults(func=cmd_find)

    p_activate = sub.add_parser(
        "activate",
        help=(
            "activate the on-screen element matching a label substring via "
            "the Dart VM Service's semantics tree (platform-uniform, no "
            "coordinates; needs --vm-service)"
        ),
    )
    p_activate.add_argument("pattern")
    p_activate.add_argument("-n", "--dry-run", action="store_true")
    p_activate.set_defaults(func=cmd_activate)

    p_scroll = sub.add_parser(
        "scroll",
        help=(
            "invoke a scrollUp/scrollDown/scrollLeft/scrollRight semantics "
            "action on a node by id (platform-uniform, no coordinates; needs "
            "--vm-service). Get BOTH the id and the exact action name from "
            "`find` or a PARTIAL capture reported by check_ui_snapshot.py -- "
            "do not guess 'down' means scrollDown: Flutter names these "
            "actions after the gesture, not the page direction, and a "
            "reversed/bottom-up list has them swapped."
        ),
    )
    p_scroll.add_argument("id", type=int, help="semantics node id to scroll")
    p_scroll.add_argument(
        "action",
        choices=["scrollUp", "scrollDown", "scrollLeft", "scrollRight"],
        help="the exact action name from that node's `actions` list",
    )
    p_scroll.set_defaults(func=cmd_scroll)

    p_set_text = sub.add_parser(
        "set-text",
        help=(
            "set the text of a semantics node by id via SemanticsAction."
            "setText (platform-uniform, no coordinates; needs --vm-service). "
            "Get the id from `find` or a PARTIAL capture reported by "
            "check_ui_snapshot.py -- the node's `actions` list must contain "
            "'setText'. Do not pick the node by label: on a login screen a "
            "substring/smallest-area match selects the password-visibility "
            "toggle instead of the field."
        ),
    )
    p_set_text.add_argument("id", type=int, help="semantics node id to fill")
    p_set_text.add_argument("text", help="text to set in that node")
    p_set_text.set_defaults(func=cmd_set_text)

    p_tap_id = sub.add_parser(
        "tap-id",
        help=(
            "invoke a semantics action on a node by id (platform-uniform, no "
            "coordinates; needs --vm-service). Get BOTH the id and the exact "
            "action name from `find` or a PARTIAL capture -- do not guess the "
            "action, and do not pick the node by label."
        ),
    )
    p_tap_id.add_argument("id", type=int, help="semantics node id to act on")
    p_tap_id.add_argument(
        "action",
        help="the exact SemanticsAction name from that node's `actions` list",
    )
    p_tap_id.set_defaults(func=cmd_tap_id)

    p_seek = sub.add_parser(
        "seek",
        help=(
            "seek the mounted media player (video fullscreen preview or "
            "audio voice bar) by fraction or absolute position (needs "
            "--vm-service). Open/start the player first: video = activate "
            "'Play video' / a video tile; audio = activate the play button "
            "on a voice-message bubble. Fraction is preferred when you know "
            "the relative target ('middle of the clip') and not the duration."
        ),
    )
    p_seek.add_argument(
        "kind",
        choices=["video", "audio"],
        help="which player: 'video' (fullscreen) or 'audio' (voice bar)",
    )
    p_seek.add_argument(
        "--fraction",
        type=float,
        help="seek to this fraction of the total duration, in [0.0, 1.0]",
    )
    p_seek.add_argument(
        "--position-ms",
        type=int,
        help="seek to this absolute position in milliseconds",
    )
    p_seek.set_defaults(func=cmd_seek)

    args = parser.parse_args(argv)

    try:
        # build-args is purely local; find/activate always go over the VM
        # Service and never need an adb/filesystem target. state/build-id
        # only need one when --vm-service was *not* given (their VM-Service
        # path bypasses the target entirely too -- see fetch_state). `shot`
        # always needs a real target for the pixels themselves, even with
        # --vm-service -- only its accompanying state dump can use the VM
        # Service.
        no_target_needed = args.command in (
            "build-args",
            "find",
            "activate",
            "scroll",
            "set-text",
            "tap-id",
            "seek",
        ) or (
            args.command in ("state", "build-id") and args.vm_service
        )
        target = None if no_target_needed else make_target(args)
        return args.func(target, args)
    except DevCtlError as err:
        print(f"devctl: {err}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
