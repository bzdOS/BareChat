#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_STAND_RELAY
# purpose: TCP relay on the loopback address in front of the test stand, so one client
#   can be cut off from the stand without touching the host network.
# intent: SIGUSR1 = drop: stop accepting and tear down every open connection;
#   SIGUSR2 = restore: listen again on the same port. Nothing but a socket of this
#   process is changed; it listens on 127.0.0.1 only.
# context: stand_relay.py <upstream-url> <port-file> [port]. Writes the chosen port
#   (one number) to <port-file> once listening. Port 0 or none = a free port.
#   Plain http upstream only. Standard library only.
# END_STAND_RELAY
import os
import signal
import socket
import sys
import threading
import urllib.parse

HOST = "127.0.0.1"


def parse_upstream(url):
    """purpose: split an http base URL. input: url. output: (host, port). sideEffects: none."""
    u = urllib.parse.urlparse(url)
    if u.scheme != "http" or not u.hostname:
        raise SystemExit("stand_relay: upstream must be an http URL")
    return u.hostname, u.port or 80


class Relay:
    """purpose: the relay state. input: upstream (host, port), port. sideEffects: sockets."""

    def __init__(self, upstream, port):
        self.upstream = upstream
        self.port = port
        self.lock = threading.Lock()
        self.conns = set()
        self.listener = None

    def listen(self):
        """purpose: bind the loopback listener. output: none. sideEffects: opens a socket."""
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind((HOST, self.port))
        s.listen(64)
        s.settimeout(0.2)
        self.port = s.getsockname()[1]
        self.listener = s

    def drop(self):
        """purpose: stop accepting and cut every connection. sideEffects: closes sockets."""
        if self.listener is not None:
            self.listener.close()
            self.listener = None
        with self.lock:
            conns, self.conns = self.conns, set()
        for c in conns:
            try:
                c.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            c.close()

    def _pump(self, a, b):
        try:
            while True:
                d = a.recv(65536)
                if not d:
                    break
                b.sendall(d)
        except OSError:
            pass
        for c in (a, b):
            try:
                c.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass

    def _serve(self, client):
        try:
            up = socket.create_connection(self.upstream, timeout=10)
            up.settimeout(None)
        except OSError:
            client.close()
            return
        with self.lock:
            self.conns.update((client, up))
        t = threading.Thread(target=self._pump, args=(up, client), daemon=True)
        t.start()
        self._pump(client, up)
        t.join()
        with self.lock:
            self.conns.discard(client)
            self.conns.discard(up)
        client.close()
        up.close()

    def accept_once(self):
        """purpose: accept one connection if listening. sideEffects: starts a thread."""
        s = self.listener
        if s is None:
            return
        try:
            c, _ = s.accept()
        except (socket.timeout, OSError):
            return
        c.settimeout(None)
        threading.Thread(target=self._serve, args=(c,), daemon=True).start()


def main(argv):
    """purpose: run until SIGTERM. input: argv. sideEffects: signals, port file."""
    if len(argv) < 3:
        raise SystemExit("usage: stand_relay.py <upstream-url> <port-file> [port]")
    r = Relay(parse_upstream(argv[1]), int(argv[3]) if len(argv) > 3 else 0)
    want = {"drop": False, "restore": False, "stop": False}
    signal.signal(signal.SIGUSR1, lambda *_: want.update(drop=True))
    signal.signal(signal.SIGUSR2, lambda *_: want.update(restore=True))
    signal.signal(signal.SIGTERM, lambda *_: want.update(stop=True))
    r.listen()
    tmp = argv[2] + ".tmp"
    with open(tmp, "w") as f:
        f.write("%d\n" % r.port)
    os.replace(tmp, argv[2])
    while not want["stop"]:
        if want["drop"]:
            want["drop"] = False
            r.drop()
        if want["restore"]:
            want["restore"] = False
            if r.listener is None:
                r.listen()
        if r.listener is None:
            threading.Event().wait(0.1)
        else:
            r.accept_once()
    r.drop()


if __name__ == "__main__":
    main(sys.argv)
