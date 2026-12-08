#!/usr/bin/env bash
# Usage: tests/run.sh [DIR]
# Runs every test_*.sh in DIR (default tests/) from the repo root.
set -uo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
dir=${1:-tests}
cd "$root"

failed=0
shopt -s nullglob
tests=("$dir"/test_*.sh)
if ((${#tests[@]} == 0)); then
  echo "no tests in $dir" >&2
  exit 1
fi
for t in "${tests[@]}"; do
  if bash -euo pipefail "$t"; then
    echo "ok   $t"
  else
    echo "FAIL $t"
    failed=1
  fi
done
exit $failed
