#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
BUILDER="$REPO_ROOT/builder/build-bundle.sh"

bash -n "$BUILDER"
bash -n "$REPO_ROOT/templates/linux/install.sh"

help_output="$($BUILDER --help)"
grep -q -- '--python VERSION' <<< "$help_output"
grep -q -- 'windows-x64' <<< "$help_output"
grep -q -- 'linux-x64-glibc' <<< "$help_output"

dry_output="$($BUILDER --python 3.12 --target all --dry-run --yes)"
grep -q 'Resolved Python:' <<< "$dry_output"
grep -q 'windows-x64 uv:' <<< "$dry_output"
grep -q 'windows-x64 Python:' <<< "$dry_output"
grep -q 'linux-x64-glibc uv:' <<< "$dry_output"
grep -q 'linux-x64-glibc Python:' <<< "$dry_output"
grep -q 'Dry run complete' <<< "$dry_output"

if "$BUILDER" --python invalid --target all --dry-run --yes >/dev/null 2>&1; then
  echo "Expected invalid Python version to fail" >&2
  exit 1
fi
if "$BUILDER" --python 3.12 --target unsupported --dry-run --yes >/dev/null 2>&1; then
  echo "Expected invalid target to fail" >&2
  exit 1
fi

printf 'Static and dry-run tests passed.\n'

