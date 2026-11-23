#!/usr/bin/env python3
"""Personal launchd job. Only the signed-in agy CLI talks to the quota service."""
import argparse
from contextlib import closing
import datetime
import json
import os
from pathlib import Path
import re
import select
import signal
import subprocess
import tempfile
import time

DIRECTORY = Path.home() / "Library/Application Support/QuotaBar"
SNAPSHOT = "antigravity-quota.json"


def read_json(path):
    try:
        return json.loads(path.read_bytes())
    except (FileNotFoundError, ValueError):
        return {}


def active_session(directory):
    state = read_json(directory / "collector-session.json")
    if not state:
        return None
    # A force-quit can leave a session file behind. Check the owner before querying.
    command = subprocess.run(["/bin/ps", "-p", str(state["pid"]), "-o", "comm="],
                             capture_output=True, text=True).stdout.strip()
    return state if Path(command).name == "QuotaBar" else None


def reset_timestamp(value):
    if not value:
        return None
    date = datetime.datetime.fromisoformat(value.replace("Z", "+00:00"))
    return date.timestamp() if date.year > 1970 else None


def snapshot(report, now):
    command = report.get("command", {})
    if report.get("status") != "SUCCESS" or command.get("name") != "usage":
        raise ValueError("Expected a successful usage report")
    groups = []
    for group in command["data"]["groups"]:
        buckets = []
        for bucket in group["buckets"]:
            fraction = bucket.get("remaining_fraction")
            if fraction is not None and not 0 <= fraction <= 1:
                raise ValueError("Invalid remaining fraction")
            buckets.append(dict(id=bucket["id"], name=bucket["name"], window=bucket.get("window", ""),
                                remainingFraction=fraction, remainingAmount=bucket.get("remaining_amount"),
                                disabled=bucket.get("disabled", False) or bucket.get("enabled") is False,
                                resetAt=reset_timestamp(bucket.get("reset_time"))))
        if buckets:
            groups.append(dict(name=group["name"], buckets=buckets))
    if not groups:
        raise ValueError("No quota windows")
    return dict(capturedAt=now, groups=groups)


def write_snapshot(directory, data):
    with tempfile.NamedTemporaryFile(mode="w", dir=directory, delete=False) as file:
        temp = Path(file.name)
        try:
            json.dump(data, file, allow_nan=False)
            file.close()
            temp.replace(directory / SNAPSHOT)
        finally:
            temp.unlink(missing_ok=True)


def collect(agy):
    # Older print-mode versions could treat /usage as a model prompt.
    version = subprocess.check_output([agy, "--version"], timeout=5, text=True, stderr=subprocess.DEVNULL)
    match = re.search(r"\b(\d+)\.(\d+)\.(\d+)\b", version)
    if not match or tuple(map(int, match.groups())) < (1, 1, 11):
        raise ValueError("Requires agy 1.1.11 or later")
    with tempfile.TemporaryDirectory() as work:
        # An expired login should back off unattended rather than open a sign-in window.
        (Path(work) / "open").symlink_to("/usr/bin/false")
        env = dict(os.environ, PATH=work + ":" + os.environ.get("PATH", ""), BROWSER="/usr/bin/false")
        with subprocess.Popen([agy, "-p", "/usage", "--output-format", "json"], env=env, cwd=work,
                              stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              start_new_session=True) as process:
            try:
                output, _ = process.communicate(timeout=60)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)
                process.communicate()
                raise
            if process.returncode:
                raise ValueError("agy could not refresh quota")
    return snapshot(json.loads(output), time.time())


def delay(minutes, failures):
    return min(3600, 60 * minutes * 2 ** min(failures, 4))


class Schedule:
    def __init__(self):
        self.state = None
        self.due = 0
        self.failures = 0

    def update(self, state, last, now):
        old, self.state = self.state, state
        if not state or state == old:
            return
        minutes = state["minutes"]
        if not old or state["session"] != old["session"] or state["wake"] != old["wake"]:
            self.failures = 0
            self.due = last.get("capturedAt", 0) + delay(minutes, 0)
            if any(b["resetAt"] is not None and b["resetAt"] <= now
                   for g in last.get("groups", []) for b in g["buckets"]):
                self.due = now
        elif minutes != old["minutes"]:
            self.due = now + delay(minutes, 0)

    def completed(self, success, now):
        self.failures = 0 if success else self.failures + 1
        self.due = now + delay(self.state["minutes"], self.failures)


def serve(directory, agy, session_reader=active_session):
    schedule = Schedule()
    with closing(select.kqueue()) as queue:
        fd = os.open(directory, os.O_RDONLY)
        try:
            event = select.kevent(fd, filter=select.KQ_FILTER_VNODE, flags=select.KQ_EV_ADD | select.KQ_EV_CLEAR,
                                  fflags=select.KQ_NOTE_WRITE)
            queue.control([event], 0, 0)
            while True:
                state = session_reader(directory)
                schedule.update(state, read_json(directory / SNAPSHOT), time.time())
                if state and schedule.due <= time.time():
                    try:
                        result = collect(agy)
                        current = session_reader(directory)
                        if current and current["session"] == state["session"] and current["wake"] == state["wake"]:
                            write_snapshot(directory, result)
                        schedule.completed(True, time.time())
                    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
                        schedule.completed(False, time.time())
                    continue
                wait = max(0, schedule.due - time.time()) if state else None
                queue.control([], 1, wait)
        finally:
            os.close(fd)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--agy", required=True)
    args = parser.parse_args()
    os.environ["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
    DIRECTORY.mkdir(parents=True, exist_ok=True)
    serve(DIRECTORY, args.agy)
