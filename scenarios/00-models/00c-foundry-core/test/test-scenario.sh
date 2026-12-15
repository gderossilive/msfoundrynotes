#!/usr/bin/env bash
set -Eeuo pipefail
scenario_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
repo_root=$(cd "$scenario_root/../../.." && pwd)
"$repo_root/scripts/test-scenario.sh" "$scenario_root" "${1:---static}"
(
  cd "$scenario_root/../app"
  python3 -m unittest -v test_token_limit_demo.py test_usage_report.py
)