import multiprocessing
import json
from pathlib import Path
import sys
import tempfile
import time
import unittest

import antigravity_collector as collector


def fixture_session(directory):
    return collector.read_json(directory / "collector-session.json") or None


REPORT = {"status": "SUCCESS", "command": {"name": "usage", "data": {"groups": [
    {"name": "Gemini Models", "buckets": [
        {"id": "gemini-weekly", "name": "Weekly", "window": "weekly", "remaining_fraction": 0.92},
        {"id": "gemini-5h", "name": "5h", "window": "5h", "remaining_fraction": 0,
         "reset_time": "2026-12-01T12:00:00Z"}]},
    {"name": "Gemini 4 Argon", "buckets": [{"id": "argon", "name": "Weekly", "remaining_fraction": 1,
                                          "reset_time": "1970-01-01T00:00:00Z"}]}]}}}


class CollectorChecks(unittest.TestCase):
    def test_schedule(self):
        s = collector.Schedule()
        state = dict(pid=123, session="one", minutes=5, wake=0)
        last = {"capturedAt": 1000}
        s.update(state, last, 1010)
        self.assertEqual(s.due, 1300)
        s.completed(False, 1307)
        self.assertEqual(s.due, 1907)
        s.completed(False, 1910)
        self.assertEqual(s.due, 3110)
        s.completed(True, 3115)
        self.assertEqual(s.due, 3415)
        s.update(dict(state, minutes=1), last, 3120)
        self.assertEqual(s.due, 3180)
        s.update(dict(state, wake=1), last, 4000)
        self.assertLessEqual(s.due, 4000)
        s.update(None, last, 4010)
        s.update(dict(state, session="new"), {"capturedAt": 4000}, 4100)
        self.assertEqual(s.due, 4300)
        self.assertEqual(collector.delay(5, 8), 3600)
        self.assertEqual(collector.delay(1, 8), 960)

    def test_real_scheduler_with_fixture_cli(self):
        with tempfile.TemporaryDirectory() as temp:
            d = Path(temp)
            fake = d / "agy"
            fake.write_text(f"#!{sys.executable}\n" + """
import sys,json
from pathlib import Path
root=Path(__file__).parent
if sys.argv[1:] == ["--version"]:
    print("1.5.14");sys.exit()
assert sys.argv[1:] == ["-p","/usage","--output-format","json"]
with (root/"calls").open("a") as f: print("usage",file=f)
mode=(root/"mode").read_text()
if mode=="network":sys.exit(1)
if mode=="auth":print('{"status":"ERROR"}');sys.exit()
print((root/"report").read_text())
""")
            fake.chmod(0o700)
            (d / "report").write_text(json.dumps(REPORT))
            (d / "mode").write_text("ok")
            session = d / "collector-session.json"
            quota = d / collector.SNAPSHOT
            def activate(wake):
                change = d / "temp-control"
                change.write_text(json.dumps(dict(session="one", minutes=5, wake=wake)))
                change.replace(session)
            def wait(check):
                for _ in range(200):
                    if check():
                        return
                    time.sleep(0.025)
                self.fail("Timed out waiting for personal collector")
            process = multiprocessing.get_context("spawn").Process(target=collector.serve,
                args=(d, str(fake), fixture_session))
            process.start()
            try:
                activate(0)
                wait(quota.exists)
                first = collector.read_json(quota)
                self.assertEqual(first["groups"][0]["buckets"][1]["remainingFraction"], 0)
                self.assertIsNone(first["groups"][1]["buckets"][0]["resetAt"])
                self.assertEqual(quota.stat().st_mode & 0o777, 0o600)
                first["capturedAt"] -= 1000
                collector.write_snapshot(d, first)
                saved = quota.read_bytes()
                for index, mode in enumerate(["network", "auth", "ok"], 1):
                    (d / "mode").write_text(mode)
                    activate(index)
                    wait(lambda: len((d / "calls").read_text().splitlines()) == index + 1)
                    if mode != "ok":
                        self.assertEqual(quota.read_bytes(), saved)
                wait(lambda: quota.read_bytes() != saved)
                session.unlink()
                collector.write_snapshot(d, first)  # Expired while the app is closed.
                time.sleep(0.15)
                self.assertEqual(len((d / "calls").read_text().splitlines()), 4)
                activate(0)
                wait(lambda: quota.read_bytes() != saved)
                self.assertEqual(len((d / "calls").read_text().splitlines()), 5)
            finally:
                process.terminate()
                process.join(5)


if __name__ == "__main__":
    unittest.main()
