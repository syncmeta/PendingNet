#!/usr/bin/env python3
"""Report proxy traffic without collecting destinations or authentication data."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import time

LOG = Path("/var/log/pendingnet-relay/bytes")
STATE = Path("/var/lib/pendingnet-traffic")
LEGACY = Path("/etc/pendingnet/user-traffic.json")


def add(totals, user, upload, download):
    entry = totals.setdefault(user, {"upload": 0, "download": 0})
    entry["upload"] += upload
    entry["download"] += download


def count(path, totals, live=False):
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as file:
        if not stat.S_ISREG(os.fstat(file.fileno()).st_mode):
            raise ValueError("Expected a regular counter file")
        for line in file:
            if live and not line.endswith(b"\n"):
                break
            if not re.fullmatch(rb"[a-zA-Z0-9_.-]{1,96} [0-9]{1,20} [0-9]{1,20}\n", line):
                raise ValueError("Invalid relay counter record")
            user, up, down = line.split()
            add(totals, user.decode("ascii"), int(up), int(down))


def report(legacy, relay):
    users, total = {}, {}
    for source in (legacy, relay):
        for user, value in source.items():
            add(users, user, value["upload"], value["download"])
            add(total, "all", value["upload"], value["download"])
    return {"users": users, "total": total.get("all", {"upload": 0, "download": 0}), "relay": relay}


def reopen(old):
    # Wait for the actual descriptor to close before accounting the rotated file.
    pid = int(subprocess.check_output(["systemctl", "show", "-p", "MainPID", "--value",
                                       "pendingnet-relay.service"]))
    if not pid:
        return True
    subprocess.run(["systemctl", "kill", "--kill-whom=main", "--signal=USR1",
                    "pendingnet-relay.service"], check=True)
    for _ in range(50):
        time.sleep(0.1)
        try:
            if not any(fd.samefile(old) for fd in Path(f"/proc/{pid}/fd").glob("*")):
                return True
        except FileNotFoundError:
            continue
    # An idle Envoy reopens lazily on the next request. Leave pending data readable.
    return False


def collect(log, state, compact):
    ledger = state / "relay.json"
    checkpoint = json.loads(ledger.read_bytes()) if ledger.exists() else {"users": {}}
    totals = checkpoint["users"]
    old = log.with_suffix(".pending")
    if compact and not old.exists() and log.exists() and log.stat().st_size >= 1024 * 1024:
        log.rename(old)
    if old.exists():
        info = old.lstat()
        stamp = [info.st_dev, info.st_ino, info.st_ctime_ns, info.st_size]
        if checkpoint.get("processed") != stamp:
            if compact:
                if not reopen(old):
                    return totals
                info = old.lstat()
                stamp = [info.st_dev, info.st_ino, info.st_ctime_ns, info.st_size]
            count(old, totals, live=not compact)
            if compact:
                tmp = ledger.with_suffix(".new")
                tmp.write_text(json.dumps({"users": totals, "processed": stamp}))
                tmp.replace(ledger)
        if compact:
            old.unlink()
    if not compact and log.exists():
        count(log, totals, live=True)
    return totals


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--compact", action="store_true")
    args = parser.parse_args()
    os.umask(0o077)
    STATE.mkdir(mode=0o700, exist_ok=True)
    with (STATE / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        relay = collect(LOG, STATE, args.compact)
        if not args.compact:
            legacy = json.loads(LEGACY.read_bytes())["totals"] if LEGACY.exists() else {}
            print(json.dumps(report(legacy, relay), indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
