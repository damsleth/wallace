#!/usr/bin/env python3
"""Private sampler child: enforce complete-sample deadlines and own load processes."""
import os
import select
import signal
import subprocess
import sys
import tempfile
import time

# A complete safety sample must finish within this time, including the first.
DEADLINE = 5.0

CPU = r'''import os, sys, time
parent = int(sys.argv[3])
while os.getppid() == parent:
    try:
        if time.monotonic() - float(open(sys.argv[1]).read()) >= float(sys.argv[2]):
            break
    except (OSError, ValueError):
        break
    until = time.monotonic() + 0.1
    while time.monotonic() < until:
        pass
'''
GPU = r'''import os, signal, subprocess, sys, time
parent = int(sys.argv[3])
try:
    if os.getppid() != parent:
        sys.exit(1)
    child = subprocess.Popen(sys.argv[4:], stdin=subprocess.DEVNULL)
    while child.poll() is None and os.getppid() == parent:
        try:
            if time.monotonic() - float(open(sys.argv[1]).read()) >= float(sys.argv[2]):
                break
        except (OSError, ValueError):
            break
        time.sleep(0.1)
finally:
    os.killpg(os.getpgrp(), signal.SIGKILL)
'''


def main():
    parent, count, out, *command = sys.argv[1:]
    parent, count = int(parent), int(count)
    children = []
    gpu = None
    started = False
    last = time.monotonic()
    directory = tempfile.TemporaryDirectory(prefix='thermal-watchdog-')
    freshness = os.path.join(directory.name, 'fresh')
    def publish():
        with open(freshness + '.new', 'w') as f:
            f.write(str(last))
        os.replace(freshness + '.new', freshness)
    publish()
    print("READY", flush=True)
    try:
        while True:
            remaining = DEADLINE - (time.monotonic() - last)
            if remaining <= 0 or not select.select([sys.stdin.buffer], [], [], max(0, remaining))[0]:
                with open(out, "a") as log:
                    log.write("RESULT STOP 3 safety sample stale\n")
                os.kill(parent, signal.SIGKILL)
                return 3
            event = os.read(0, 1)
            if not event:
                return 3
            if time.monotonic() - last >= DEADLINE:
                with open(out, "a") as log:
                    log.write("RESULT STOP 3 safety sample stale\n")
                os.kill(parent, signal.SIGKILL)
                return 3
            if started and any(p.poll() is not None for p in children):
                with open(out, 'a') as log:
                    log.write('RESULT STOP 3 load process stopped\n')
                os.kill(parent, signal.SIGKILL)
                return 3
            if event == b'H':
                last = time.monotonic()
                publish()
                print("FRESH", flush=True)
            elif event == b'S' and not started:
                started = True
                for _ in range(count):
                    children.append(subprocess.Popen([sys.executable, '-c', CPU, freshness, str(DEADLINE), str(os.getpid())], stdin=subprocess.DEVNULL,
                                                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
                if command:
                    with open(out + '.gpu', 'ab') as log:
                        gpu = subprocess.Popen([sys.executable, '-c', GPU, freshness, str(DEADLINE), str(os.getpid()), *command], stdin=subprocess.DEVNULL,
                                               stdout=log, stderr=log, start_new_session=True)
                        children.append(gpu)
                print('LOAD ' + ' '.join(str(p.pid) for p in children), flush=True)
            elif event == b'Q':
                return 0
            else:
                return 3
            if started and any(p.poll() is not None for p in children):
                with open(out, 'a') as log:
                    log.write('RESULT STOP 3 load process stopped\n')
                os.kill(parent, signal.SIGKILL)
                return 3
    finally:
        for p in children:
            if p is gpu:
                # The foreground supervisor can die before its process group does.
                try:
                    os.killpg(p.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
            elif p.poll() is None:
                p.kill()
        for p in children:
            p.wait()
        directory.cleanup()


if __name__ == '__main__':
    main()
