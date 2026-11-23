#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift run --build-system native QuotaCoreChecks
swift run --build-system native QuotaBar --self-test
bash scripts/test-installer.sh
python3 scripts/test-antigravity.py
