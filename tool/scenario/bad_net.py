#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_AI_HEADER
# purpose: A bad network in one process: a loopback TCP proxy that delays every exchange by 0.25 to 9 s, drops
#   connections and goes away altogether now and then. Nothing on the host (routes, firewall, qdisc) is touched.
# intent: The freeze of a client on a bad network shows only when the network is bad; a run needs one on demand,
#   switchable between good and bad while the app stays connected to the same address.
# context: Delay is drawn once per exchange (the first bytes after a pause), log-uniform, so the median is near
#   1.5 s and the tail reaches the upper bound; later bytes of the same exchange keep their order and are never
#   released before the earlier ones. Used by perf_soak.py.
# PUBLIC_API: BadNet (start, stop, bad, stats)
# END_AI_HEADER
"""A loopback proxy that behaves like a bad mobile network."""
import asyncio
import math
import random
import threading
import time


class BadNet:
    """Proxy from a free loopback port to (host, port), run on its own thread."""

    def __init__(self, port, low=0.25, high=9.0, drop=0.02, outage_every=240.0, outage_secs=20.0, seed=None):
        self.target = port
        self.low, self.high, self.drop = low, high, drop
        self.outage_every, self.outage_secs = outage_every, outage_secs
        self.bad = False
        self.stats = {"connections": 0, "exchanges": 0, "dropped": 0, "refused": 0, "outages": 0, "delay_sum": 0.0}
        self._rng = random.Random(seed)
        self._writers = set()
        self._down_until = 0.0
        self.port = None

    def start(self):
        ready = threading.Event()
        self._loop = asyncio.new_event_loop()

        def run():
            asyncio.set_event_loop(self._loop)
            server = self._loop.run_until_complete(asyncio.start_server(self._serve, "127.0.0.1", 0))
            self.port = server.sockets[0].getsockname()[1]
            self._loop.create_task(self._outages())
            ready.set()
            self._loop.run_forever()
            left = asyncio.all_tasks(self._loop)
            for task in left:
                task.cancel()
            self._loop.run_until_complete(asyncio.gather(*left, return_exceptions=True))
            server.close()
            self._loop.close()

        self._thread = threading.Thread(target=run, daemon=True)
        self._thread.start()
        ready.wait()
        return "http://127.0.0.1:%d" % self.port

    def stop(self):
        self._loop.call_soon_threadsafe(self._loop.stop)
        self._thread.join(10)

    def _delay(self):
        return math.exp(self._rng.uniform(math.log(self.low), math.log(self.high)))

    def _abort_all(self):
        for w in list(self._writers):
            w.transport.abort()
        self._writers.clear()

    # START_OUTAGES
    # purpose: While the network is bad, take it down for outage_secs every outage_every seconds.
    # END_OUTAGES
    async def _outages(self):
        since = None
        while True:
            await asyncio.sleep(1)
            if not self.bad or not self.outage_every:
                since = None
                continue
            since = since or time.monotonic()
            if time.monotonic() - since >= self.outage_every:
                self.stats["outages"] += 1
                self._down_until = time.monotonic() + self.outage_secs
                self._abort_all()
                since = None

    async def _serve(self, reader, writer):
        if self.bad and time.monotonic() < self._down_until:
            self.stats["refused"] += 1
            writer.transport.abort()
            return
        try:
            up_reader, up_writer = await asyncio.open_connection("127.0.0.1", self.target)
        except OSError:
            writer.transport.abort()
            return
        self.stats["connections"] += 1
        self._writers.update((writer, up_writer))
        pipes = [asyncio.ensure_future(self._pipe(reader, up_writer)),
                 asyncio.ensure_future(self._pipe(up_reader, writer))]
        await asyncio.wait(pipes, return_when=asyncio.FIRST_COMPLETED)
        # One side ended: let the other drain what is already on the way.
        await asyncio.wait(pipes, timeout=self.high + 1)
        for p in pipes:
            p.cancel()
        for w in (writer, up_writer):
            self._writers.discard(w)
            w.close()

    # START_PIPE
    # purpose: Forward one direction, releasing each chunk no earlier than its arrival plus the delay of the
    #   exchange it belongs to; a new exchange starts after 50 ms of silence and may drop the connection.
    # END_PIPE
    async def _pipe(self, reader, writer):
        queue = asyncio.Queue(maxsize=256)

        async def send():
            while True:
                due, data = await queue.get()
                if data is None:
                    break
                await asyncio.sleep(max(0.0, due - time.monotonic()))
                writer.write(data)
                await writer.drain()
            writer.write_eof()

        sender = asyncio.ensure_future(send())
        last, delay = 0.0, 0.0
        try:
            while True:
                data = await reader.read(65536)
                if not data:
                    break
                now = time.monotonic()
                if now - last > 0.05:
                    delay = 0.0
                    if self.bad:
                        self.stats["exchanges"] += 1
                        if self._rng.random() < self.drop:
                            self.stats["dropped"] += 1
                            writer.transport.abort()
                            break
                        delay = self._delay()
                        self.stats["delay_sum"] += delay
                last = now
                await queue.put((now + delay, data))
            await queue.put((0.0, None))
            await sender
        except (OSError, RuntimeError):
            pass
        finally:
            sender.cancel()
