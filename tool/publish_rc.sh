#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# Use native Windows Python from Git Bash (the Python launcher is common).
for python in python3 python py; do
  if command -v "$python" >/dev/null 2>&1; then
    args=()
    if [[ "$python" == py ]]; then args=(-3); fi
    if "$python" "${args[@]}" -c 'import sys; raise SystemExit(sys.version_info < (3, 12))' >/dev/null 2>&1; then
      exec "$python" "${args[@]}" tool/publish_rc.py "$@"
    fi
  fi
done
echo 'Install Python 3.12 or later, then reopen Git Bash.' >&2
exit 1
