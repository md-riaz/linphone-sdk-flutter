#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# --check/--help do not need a console and also work in CI.
interactive=1
for arg in "$@"; do
  case "$arg" in --check|-h|--help) interactive=0 ;; esac
done

# FVM exposes Flutter/Dart as Windows launchers. Git Bash's MSYS Python cannot
# execute them, so use the Windows Python launcher through cmd.exe when available.
if command -v cmd.exe >/dev/null 2>&1 \
  && cmd.exe /c py -3 -c "import sys; raise SystemExit(sys.version_info < (3, 12))" >/dev/null 2>&1; then
  if [[ "$interactive" == 1 && "${OSTYPE:-}" == msys* && -t 0 && -t 1 ]] \
    && command -v winpty >/dev/null 2>&1; then
    exec winpty cmd.exe /c py -3 tool/publish_rc.py "$@"
  fi
  exec cmd.exe /c py -3 tool/publish_rc.py "$@"
fi

for python in python3 python; do
  if command -v "$python" >/dev/null 2>&1 \
    && "$python" -c 'import sys; raise SystemExit(sys.version_info < (3, 12))' >/dev/null 2>&1; then
    exec "$python" tool/publish_rc.py "$@"
  fi
done
echo 'Install Python 3.12 or later, then reopen Git Bash.' >&2
exit 1
