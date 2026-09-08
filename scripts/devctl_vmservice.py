#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Minimal Dart VM Service JSON-RPC client for devctl.py.

Companion to lib/barechat/features/dev_vmservice.dart, which registers
``ext.barechat.state`` / ``ext.barechat.semantics`` / ``ext.barechat.activate``
as VM Service extensions. Those extensions are reachable identically on every
platform the Dart VM Service exists on (desktop debug/profile builds print
the URI to stdout at launch; Android needs a port forward -- see
``devctl.py``'s ``--vm-service`` help). This module only speaks the wire
protocol; ``devctl.py`` decides when to use it.

Why this exists rather than the file-poll protocol
----------------------------------------------------
``dev_diagnostics.dart``'s ``devctl.req``/``devctl.state.json`` files answer
"what is the app's state" with up to a 500ms poll delay and only on a
platform whose documents directory the host can read. The VM Service
extensions answer synchronously, over a connection that already exists for
every debug build, and -- critically -- they can also *act* on the UI by
Flutter's own semantics tree, which is what makes ``devctl.py find``/
``activate`` work on Linux (and, by the same mechanism, Windows/macOS) where
``uiautomator`` is unavailable and coordinate clicking is unreliable or,
under Wayland with no ``ydotool``/``wtype``, impossible.

Requires the ``websockets`` package (``pip install websockets``).
"""

from __future__ import annotations

import asyncio
import json
import re

try:
    import websockets
except ImportError:  # pragma: no cover - exercised only when the dep is absent
    websockets = None


class VmServiceError(RuntimeError):
    pass


def _require_websockets() -> None:
    if websockets is None:
        raise VmServiceError(
            "the `websockets` package is required for VM-Service commands "
            "(pip install websockets)"
        )


def http_to_ws(uri: str) -> str:
    """`http://host:port/token/` -> `ws://host:port/token/ws`."""
    uri = uri.strip()
    if uri.startswith("ws://") or uri.startswith("wss://"):
        return uri
    if not uri.startswith("http://") and not uri.startswith("https://"):
        raise VmServiceError(f"not a VM Service URI: {uri!r}")
    ws = "ws://" + uri[len("http://") :] if uri.startswith("http://") else (
        "wss://" + uri[len("https://") :]
    )
    if not ws.endswith("/"):
        ws += "/"
    return ws + "ws"


# Two wordings in the wild, engine-version and launcher dependent: `flutter run`
# prints "A Dart VM Service on Linux is available at:", while a debug binary
# launched directly prints "The Dart VM service is listening on http://...".
# Same URI, different sentence -- match both rather than assuming the launcher.
VM_SERVICE_URI_RE = re.compile(
    r"(?:(?:A Dart VM Service|The VM service) .* is available at: (\S+)"
    r"|The Dart VM service is listening on (\S+))"
)


def find_uri_in_text(text: str) -> str | None:
    """Extract the VM Service URI from `flutter run`/`flutter attach` output."""
    m = VM_SERVICE_URI_RE.search(text)
    if not m:
        return None
    # Two alternatives, so two groups -- whichever branch matched is the URI.
    # group(1) alone would be None for the second wording.
    return m.group(1) or m.group(2)


async def _call_async(ws_uri: str, method: str, params: dict, timeout: float):
    _require_websockets()
    async with websockets.connect(ws_uri, max_size=None, open_timeout=timeout) as ws:

        async def rpc(m: str, p: dict | None = None):
            await ws.send(json.dumps({"jsonrpc": "2.0", "id": m, "method": m, "params": p or {}}))
            while True:
                raw = await asyncio.wait_for(ws.recv(), timeout=timeout)
                msg = json.loads(raw)
                if msg.get("id") == m:
                    return msg

        vm = await rpc("getVM")
        isolates = vm.get("result", {}).get("isolates", [])
        if not isolates:
            raise VmServiceError("VM Service reports no running isolate")
        isolate_id = isolates[0]["id"]
        p = dict(params)
        p["isolateId"] = isolate_id
        resp = await rpc(method, p)
        if "error" in resp:
            err = resp["error"]
            detail = err.get("data", {}).get("details", err.get("message", ""))
            raise VmServiceError(f"{method} failed: {detail}")
        return resp["result"]


def call(ws_uri: str, method: str, params: dict | None = None, timeout: float = 10.0):
    """Synchronous wrapper: call a `ext.barechat.*` extension, return its JSON result."""
    return asyncio.run(_call_async(ws_uri, method, params or {}, timeout))


def discover_uri_from_pid_log(log_path: str) -> str | None:
    """Best-effort: scan a captured `flutter run`/`flutter attach` log file."""
    try:
        with open(log_path, "r", errors="ignore") as f:
            return find_uri_in_text(f.read())
    except OSError:
        return None


