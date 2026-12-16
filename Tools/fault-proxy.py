#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A TCP proxy on 127.0.0.1 that can slow, cut and drop what passes through it, for
Tools/test-destinations.sh. Tests tell it what to do over its control port, one command per
connection, and read its answer until it closes:

    rate <bytes/s>         throttle each direction (0: unlimited)
    rate-down <bytes/s>    throttle only what the server sends, as reads from it
    cut <bytes>            close every connection once it has carried that many bytes up (0: never)
    drop-after <bytes> <s> once that many more bytes have gone up, close every connection and
                           stop listening for <s> seconds
    down / up              close every connection and stop listening / listen again
    reset                  all of the above off
    stats                  bytes up and down, and connections made, since the last reset
    files <folder>         sha256, size and path of every file under the server's folder, read
                           in its container, hidden ones included
    mkdir /share/<name>    a folder for one test, owned by the share's user
    clear                  removes every test's folders, and what's in /small
"""

import argparse
import asyncio
import re
import subprocess
import time

LOCAL = "127.0.0.1"
FOLDERS = {"/share", "/small", "/locked", "/card"}


class State:
    def __init__(self):
        self.reset()
        self.connections = set()
        self.listener = None

    def reset(self):
        self.rate = 0
        self.down_rate = 0
        self.cut = 0
        self.drop_at = None
        self.down_for = 0.0
        self.down_until = 0.0
        self.is_down = False
        self.up_bytes = 0
        self.down_bytes = 0
        self.made = 0

    def refusing(self):
        return self.is_down or time.monotonic() < self.down_until

    def close_all(self):
        for writer in list(self.connections):
            abort(writer)
        # Refused, as by a server that's gone, rather than let in and cut off, which an SMB client
        # can take for a refused password.
        if self.refusing() and self.listener:
            self.listener.close()
            self.listener = None


async def listen(state, port, handler):
    while True:
        if not state.refusing() and not state.listener:
            state.listener = await asyncio.start_server(handler, LOCAL, port)
        await asyncio.sleep(0.05)


def abort(writer):
    # A reset rather than a goodbye, as when a network goes.
    transport = writer.transport
    if transport and not transport.is_closing():
        transport.abort()


async def pipe(state, reader, writer, upward, carried, ends):
    try:
        while True:
            data = await reader.read(65536)
            if not data:
                break
            if upward and state.cut and carried[0] + len(data) >= state.cut:
                writer.write(data[: max(0, state.cut - carried[0])])
                await writer.drain()
                break
            if upward and state.drop_at is not None and state.up_bytes + len(data) >= state.drop_at:
                state.drop_at = None
                state.down_until = time.monotonic() + state.down_for
                state.close_all()
                break
            writer.write(data)
            await writer.drain()
            carried[0] += len(data)
            if upward:
                state.up_bytes += len(data)
            else:
                state.down_bytes += len(data)
            rate = state.rate if upward else state.down_rate or state.rate
            if rate:
                await asyncio.sleep(len(data) / rate)
    except (ConnectionError, OSError):
        pass
    finally:
        ends()


async def relay(state, target, client_reader, client_writer):
    if state.refusing():
        abort(client_writer)
        return
    try:
        server_reader, server_writer = await asyncio.open_connection(LOCAL, target)
    except OSError:
        abort(client_writer)
        return
    state.made += 1
    state.connections.update([client_writer, server_writer])

    def ends():
        for writer in (client_writer, server_writer):
            abort(writer)
            state.connections.discard(writer)

    carried = [0]
    await asyncio.gather(
        pipe(state, client_reader, server_writer, True, carried, ends),
        pipe(state, server_reader, client_writer, False, [0], ends),
    )


def files(container, folder):
    if folder not in FOLDERS:
        return "error: no such folder\n"
    script = f'cd {folder} && find . -type f | while IFS= read -r f; do echo "$(sha256sum < "$f" | cut -c1-64) $(stat -c %s "$f") ${{f#./}}"; done'
    done = subprocess.run(["docker", "exec", container, "sh", "-c", script], capture_output=True, text=True, timeout=120)
    return done.stdout if done.returncode == 0 else f"error: {done.stderr.strip()}\n"


def in_container(container, script):
    done = subprocess.run(["docker", "exec", container, "sh", "-c", script], capture_output=True, text=True, timeout=120)
    return "ok\n" if done.returncode == 0 else f"error: {done.stderr.strip()}\n"


async def control(state, container, reader, writer):
    try:
        words = (await reader.readline()).decode().split()
        command, arguments = (words[0], words[1:]) if words else ("", [])
        answer = "ok\n"
        if command == "rate":
            state.rate = int(arguments[0])
        elif command == "rate-down":
            state.down_rate = int(arguments[0])
        elif command == "cut":
            state.cut = int(arguments[0])
        elif command == "drop-after":
            state.drop_at = state.up_bytes + int(arguments[0])
            state.down_for = float(arguments[1])
        elif command == "down":
            state.is_down = True
            state.close_all()
        elif command == "up":
            state.is_down = False
            state.down_until = 0.0
        elif command == "reset":
            state.reset()
        elif command == "stats":
            answer = f"up {state.up_bytes} down {state.down_bytes} made {state.made} open {len(state.connections) // 2}\n"
        elif command == "files" and container:
            answer = await asyncio.to_thread(files, container, arguments[0] if arguments else "")
        elif command == "mkdir" and container and re.fullmatch(r"/share/Run-[A-Za-z0-9-]+", arguments[0]):
            answer = await asyncio.to_thread(in_container, container, f"mkdir {arguments[0]} && chown test {arguments[0]}")
        elif command == "clear" and container:
            answer = await asyncio.to_thread(in_container, container, "rm -rf /share/Run-* /small/* && mkdir /small/Camera && chown test /small/Camera")
        else:
            answer = "error: unknown command\n"
    except (IndexError, ValueError):
        answer = "error: bad arguments\n"
    writer.write(answer.encode())
    await writer.drain()
    writer.close()


async def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--listen", type=int, required=True)
    parser.add_argument("--target", type=int, required=True, help="port of the server on 127.0.0.1")
    parser.add_argument("--control", type=int, required=True)
    parser.add_argument("--container", help="the server's container, for `files`")
    options = parser.parse_args()
    state = State()
    controller = await asyncio.start_server(lambda r, w: control(state, options.container, r, w), LOCAL, options.control)
    async with controller:
        await asyncio.gather(listen(state, options.listen, lambda r, w: relay(state, options.target, r, w)), controller.serve_forever())


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        pass
