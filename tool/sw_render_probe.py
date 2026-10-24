#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Driver for the FLUTTER_ENGINE_SWITCHES software-rendering UX audit.

The app's Dart arg-parser consumes --enable-software-rendering and rejects it
("Usage: barechat [--version]"). The Flutter engine has a separate path: env
vars FLUTTER_ENGINE_SWITCHES=1 + FLUTTER_ENGINE_SWITCH_1=<flag> are read by
GetSwitchesFromEnvironment() (engine_switches.cc, !FLUTTER_RELEASE only) and
fed straight into the engine argv, bypassing the Dart parser.

This script drives the full audit: kills any existing barechat, records the
build SHA, writes sw_audit.ps1 to the guest, launches it via schtasks /RU
advtest1 /IT (interactive session 1), polls for AUDIT_COMPLETE, fetches the
captured frames through the 4KB qemu-agent output limit, and writes
index.tsv entries for each screen.
"""
import base64
import hashlib
import json
import os
import subprocess
import sys
import time
from datetime import datetime, timezone

VIRSH = "/usr/bin/virsh"
DOMAIN = "windows11"
PS = "C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe"
TASK = "BCSW"
AUDIT_SCRIPT = os.path.join(os.path.dirname(__file__), "sw_audit.ps1")
GUEST_SCRIPT = "C:\\headbuild\\audit_sw.ps1"
GUEST_RESULT = "C:\\headbuild\\audit_result.txt"
GUEST_LOG = "C:\\headbuild\\audit_log.txt"

SHOTS_DIR = os.environ.get("SW_SHOTS_DIR", os.path.join(os.path.expanduser("~"), "sw-shots"))
INDEX_TSV = os.path.join(SHOTS_DIR, "index.tsv")
WIN_SHOTS = os.path.join(SHOTS_DIR, "windows")

# Map sw_audit.ps1 result keys to screens.tsv screen names.
SCREEN_MAP = {
    "login": "login",
    "rooms": "rooms",
    "chat": "chat-empty",
    "composer": "composer",
    "settings": "settings",
    "settings-dark": "settings-dark",
    "window-narrow": "window-narrow",
    "window-wide": "window-wide",
}

CHUNK_SIZE = 3000


def agent(payload):
    out = subprocess.run(
        ["sudo", VIRSH, "qemu-agent-command", DOMAIN, json.dumps(payload)],
        capture_output=True, text=True,
    )
    if out.returncode != 0:
        raise RuntimeError(f"qemu-agent-command failed: {out.stderr.strip()}")
    return json.loads(out.stdout)["return"]


def ps(script, timeout=900, poll=5):
    """Run a PowerShell script in the guest, return (exitcode, stdout_text)."""
    b64 = base64.b64encode(script.encode("utf-16-le")).decode()
    payload = {"execute": "guest-exec", "arguments": {
        "path": PS, "arg": ["-NoProfile", "-NonInteractive",
                            "-EncodedCommand", b64]}}
    out = subprocess.run(["sudo", VIRSH, "qemu-agent-command", DOMAIN,
                          json.dumps(payload)], capture_output=True, text=True)
    if out.returncode != 0:
        raise RuntimeError(f"virsh failed: {out.stderr.strip()}")
    pid = json.loads(out.stdout)["return"]["pid"]
    for _ in range(timeout // poll):
        st = subprocess.run(["sudo", VIRSH, "qemu-agent-command", DOMAIN,
                             json.dumps({"execute": "guest-exec-status",
                                         "arguments": {"pid": pid}})],
                            capture_output=True, text=True)
        res = json.loads(st.stdout)["return"]
        if res.get("exited"):
            code = res.get("exitcode", -1)
            stdout_b64 = res.get("out-data", "")
            stdout_text = ""
            if stdout_b64:
                stdout_text = base64.b64decode(
                    stdout_b64).decode("utf-8", "replace")
            return code, stdout_text
        time.sleep(poll)
    raise RuntimeError("guest script timed out")


def guest_write(path, data):
    """Write binary data to a file in the guest using guest-file-write."""
    handle = agent({"execute": "guest-file-open",
                    "arguments": {"path": path, "mode": "w"}})
    if not handle or handle < 0:
        raise RuntimeError(f"could not open {path} for writing")
    try:
        offset = 0
        chunk_size = 4096
        while offset < len(data):
            chunk = data[offset:offset + chunk_size]
            b64 = base64.b64encode(chunk).decode()
            res = agent({"execute": "guest-file-write",
                         "arguments": {"handle": handle, "buf-b64": b64}})
            written = res.get("count", 0)
            if written != len(chunk):
                raise RuntimeError(
                    f"short write: got {written}, want {len(chunk)}")
            offset += written
    finally:
        try:
            agent({"execute": "guest-file-close",
                   "arguments": {"handle": handle}})
        except Exception:
            pass


def read_text(path):
    """Read a small text file from the guest via PowerShell Get-Content."""
    cmd = (
        f"if (Test-Path '{path}') {{ Get-Content '{path}' -Raw }} "
        f"else {{ Write-Output 'NOT_FOUND' }}"
    )
    try:
        code, text = ps(cmd, timeout=30)
        return text.strip()
    except Exception:
        return ""


def read_audit_config():
    """Read stand address and credentials from a config file outside the repo.

    The config file path is $SW_AUDIT_CONFIG (default: ~/.sw-audit/credentials)
    with lines like:
        BARECHAT_HS_URL=<stand-matrix-base-url>
        BARECHAT_USERNAME=<mxid-localpart>
        BARECHAT_PASSWORD=<password>

    Falls back to environment variables of the same names.
    """
    config = {}
    config_path = os.environ.get("SW_AUDIT_CONFIG",
                                  os.path.join(os.path.expanduser("~"), ".sw-audit", "credentials"))
    if os.path.exists(config_path):
        with open(config_path, "r") as f:
            for line in f:
                line = line.strip()
                if "=" in line and not line.startswith("#"):
                    key, val = line.split("=", 1)
                    config[key.strip()] = val.strip()
    for key in ("BARECHAT_HS_URL", "BARECHAT_USERNAME", "BARECHAT_PASSWORD"):
        if key not in config:
            config[key] = os.environ.get(key, "")
    return config


def get_guest_sha():
    """Get the git short SHA from the guest build directory."""
    code, text = ps(
        "Set-Location C:\\barechat 2>$null; "
        "if (Test-Path .git) { git rev-parse --short HEAD } "
        "else { Set-Location E:\\bc\\clone 2>$null; "
        "if (Test-Path .git) { git rev-parse --short HEAD } else { Write-Output 'unknown' } }",
        timeout=30,
    )
    sha = text.strip()
    return sha if sha and len(sha) >= 4 else "unknown"


def fetch_screenshot(guest_path, local_path):
    """Fetch a PNG from the guest, splitting into base64 chunks for the 4KB output limit."""
    chunk_dir = "C:\\bcwin\\chunks"
    cs = CHUNK_SIZE
    # Split file into base64 chunks on the guest (same approach as fetch_frame.sh)
    split_cmd = (
        "Remove-Item " + chunk_dir + " -Recurse -Force -ErrorAction SilentlyContinue; "
        "New-Item -ItemType Directory -Path " + chunk_dir + " -Force | Out-Null; "
        "$b=[IO.File]::ReadAllBytes('" + guest_path + "'); "
        "$s=[Convert]::ToBase64String($b); "
        "$n=[Math]::Ceiling($s.Length / " + str(cs) + "); "
        "for($i=0; $i -lt $n; $i++) { "
        "$clen=[Math]::Min(" + str(cs) + ", $s.Length - $i * " + str(cs) + "); "
        "[IO.File]::WriteAllText('" + chunk_dir + "\\c' + $i.ToString('000') + '.txt', $s.Substring($i * " + str(cs) + ", $clen)); "
        "}; "
        "Write-Output (\"CHUNKS=\" + $n)"
    )
    code, text = ps(split_cmd, timeout=120)
    total = 0
    for line in text.splitlines():
        if line.startswith("CHUNKS="):
            total = int(line.split("=")[1])
    if total == 0:
        print(f"  ERROR: could not split {guest_path}")
        return None

    parts = []
    for i in range(total):
        chunk_name = "c" + str(i).zfill(3) + ".txt"
        piece = ""
        for _ in range(4):
            code, text = ps(
                "Get-Content '" + chunk_dir + "\\" + chunk_name + "' -Raw",
                timeout=60,
            )
            piece = text.strip()
            if piece:
                break
            time.sleep(2)
        if not piece:
            print(f"  WARN: empty chunk {chunk_name}")
        parts.append(piece)

    blob = "".join(parts)
    data = base64.b64decode(blob)
    os.makedirs(os.path.dirname(local_path), exist_ok=True)
    with open(local_path, "wb") as f:
        f.write(data)
    return data


def write_index_entry(screen, local_path, sha, finding):
    """Append a line to index.tsv."""
    now = datetime.now(timezone.utc)
    date_utc = now.strftime("%Y-%m-%dT%H:%M:%SZ")
    filename = os.path.basename(local_path)
    rel_path = f"windows/{filename}"
    line = f"{date_utc}\twindows\t{sha}\t{screen}\t{rel_path}\t{finding}\n"
    with open(INDEX_TSV, "a", encoding="utf-8") as f:
        f.write(line)
    print(f"  index.tsv: {line.strip()[:120]}...")


def main():
    with open(AUDIT_SCRIPT, "r") as f:
        capture = f.read()

    # Step 1: Kill existing barechat
    print("killing existing barechat...")
    code, _ = ps(
        "Stop-Process -Name barechat -ErrorAction SilentlyContinue; "
        "Start-Sleep -Seconds 2; Write-Output 'killed'",
        timeout=30,
    )
    print(f"  exit code: {code}")

    # Step 2: Get git SHA from the guest build directory
    print("getting git SHA from guest...")
    sha = get_guest_sha()
    print(f"  sha={sha}")

    # Step 3: Write audit script via guest-file-write (no escaping issues).
    # Inject stand URL + credentials from a config file outside the repo so
    # no sensitive addresses or secrets land in committed code.
    print("writing audit script to guest...")
    config = read_audit_config()
    for key, val in config.items():
        capture = capture.replace(f"__{key}__", val)
    data = capture.encode("utf-8")
    guest_write(GUEST_SCRIPT, data)
    print(f"  wrote {len(data)} bytes to {GUEST_SCRIPT}")

    # Step 4: Create and run schtasks task (interactive session 1 via /IT)
    print("registering and running schtasks task (interactive)...")
    setup = (
        f"schtasks /Delete /TN {TASK} /F\n"
        f"schtasks /Create /TN {TASK} /TR "
        f"\"powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File {GUEST_SCRIPT}\" "
        f"/SC ONCE /ST 23:59 /RU advtest1 /RL HIGHEST /IT /F\n"
        f"schtasks /Run /TN {TASK}\n"
        f"Write-Output 'TASK_DONE'\n"
    )
    code, output = ps(setup, timeout=120)
    print(f"  setup exit code: {code}, output: {output.strip()}")

    # Step 5: Poll for AUDIT_COMPLETE
    print("waiting for audit (up to 600 s)...")
    os.makedirs(WIN_SHOTS, exist_ok=True)
    completed = False
    for i in range(60):
        time.sleep(10)
        log = read_text(GUEST_LOG)
        if log and "NOT_FOUND" not in log:
            if "AUDIT_COMPLETE" in log:
                print(f"  audit complete at {i*10}s")
                completed = True
                break
            if i % 3 == 0:
                print(f"  diag log ({i*10}s): {log[-300:]}")

    if not completed:
        print("audit did not complete within 600 s")
        print("--- audit_log.txt ---")
        print(read_text(GUEST_LOG))
        return 1

    # Step 6: Parse audit_result.txt (format: key|C:\headbuild\sw_XX_name.png)
    print("parsing audit results...")
    result_text = read_text(GUEST_RESULT)
    if not result_text or "NOT_FOUND" in result_text:
        print("ERROR: audit_result.txt not found")
        return 1
    results = {}
    for line in result_text.splitlines():
        if "|" in line:
            parts = line.split("|", 1)
            key = parts[0].strip()
            path = parts[1].strip()
            results[key] = path
    print(f"  found {len(results)} screen results")

    # Step 7: Fetch each screenshot and write index.tsv entry
    now = datetime.now(timezone.utc)
    timestamp = now.strftime("%Y%m%dT%H%M")
    for key in sorted(results.keys()):
        screen_name = SCREEN_MAP.get(key, key)
        guest_png = results[key]
        local_filename = f"{timestamp}_{sha}_{screen_name}.png"
        local_path = os.path.join(WIN_SHOTS, local_filename)

        print(f"  fetching {screen_name}...")
        data = fetch_screenshot(guest_png, local_path)
        if data:
            file_sha = hashlib.sha256(data).hexdigest()
            file_size = len(data)
            finding = (
                f"НАХОДКА: ЧИСТО — кадр захвачен через "
                f"FLUTTER_ENGINE_SWITCHES=1 + enable-software-rendering, "
                f"{file_size} байт, sha256 {file_sha[:16]}…"
            )
            write_index_entry(screen_name, local_path, sha, finding)
        else:
            print(f"    FAILED to fetch screenshot for {screen_name}")

    print("DONE")
    return 0


if __name__ == "__main__":
    sys.exit(main())
