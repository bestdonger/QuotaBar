#!/usr/bin/env python3
"""Install or remove the current user's optional Antigravity snapshot collector."""
import argparse
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys

parser = argparse.ArgumentParser()
parser.add_argument("--uninstall", action="store_true")
args = parser.parse_args()
label = "local.quotabar.antigravity"
domain = f"gui/{os.getuid()}"
directory = Path.home() / "Library/Application Support/QuotaBar"
agent = Path.home() / "Library/LaunchAgents" / (label + ".plist")
script = directory / "antigravity_collector.py"
if not args.uninstall:
    agy = shutil.which("agy")
    if not agy:
        sys.exit("Install and sign in to agy before enabling the collector.")
if subprocess.run(["launchctl", "print", domain + "/" + label], capture_output=True).returncode == 0:
    subprocess.run(["launchctl", "bootout", domain + "/" + label], check=True)
if args.uninstall:
    agent.unlink(missing_ok=True)
    script.unlink(missing_ok=True)
else:
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    agent.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(Path(__file__).with_name(script.name), script)
    job = dict(Label=label, ProgramArguments=[sys.executable, str(script), "--agy", agy],
               KeepAlive=True, ProcessType="Background")
    agent.write_bytes(plistlib.dumps(job))
    subprocess.run(["launchctl", "bootstrap", domain, str(agent)], check=True)
