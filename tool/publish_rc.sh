#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# --check/--help do not need a console and also work in CI.
interactive=1
for arg in "$@"; do
  case "$arg" in --check|-h|--help) interactive=0 ;; esac
done

# Use native Windows Python from Git Bash (the Python launcher is common).
for python in python3 python py; do
  if command -v "$python" >/dev/null 2>&1; then
    args=()
    if [[ "$python" == py ]]; then args=(-3); fi
    if "$python" "${args[@]}" -c 'import sys; raise SystemExit(sys.version_info < (3, 12))' >/dev/null 2>&1; then
      if [[ "$interactive" == 1 && "${OSTYPE:-}" == msys* && -t 0 && -t 1 ]] &&
         ! "$python" "${args[@]}" -c 'import sys; raise SystemExit(not sys.stdin.isatty())'; then
        if command -v winpty >/dev/null 2>&1; then
          exec winpty "$python" "${args[@]}" tool/publish_rc.py "$@"
        fi
        echo 'Git Bash cannot provide a Windows console. Use Windows Terminal PowerShell:' >&2
        echo '  py -3 tool/publish_rc.py' >&2
        exit 1
      fi
      exec "$python" "${args[@]}" tool/publish_rc.py "$@"
    fi
  fi
done
echo 'Install Python 3.12 or later, then reopen Git Bash.' >&2
exit 1
