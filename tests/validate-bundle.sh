#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "Usage: $0 BUNDLE.zip [BUNDLE.zip ...]" >&2
}

(($# > 0)) || { usage; exit 1; }

for archive in "$@"; do
  [[ -f "$archive" ]] || { echo "Bundle not found: $archive" >&2; exit 1; }
  work_dir="$(mktemp -d "${TMPDIR:-/tmp}/uv-bundle-validate.XXXXXXXX")"
  trap 'rm -rf -- "$work_dir"' EXIT
  unzip -q "$archive" -d "$work_dir"

  for required in bundle.env manifest.json README.txt SHA256SUMS; do
    [[ -f "$work_dir/$required" ]] || { echo "$archive: missing $required" >&2; exit 1; }
  done

  (
    cd "$work_dir"
    sha256sum -c --quiet SHA256SUMS
  )

  target="$(jq -r '.target' "$work_dir/manifest.json")"
  python_version="$(jq -r '.python.version' "$work_dir/manifest.json")"
  grep -qx "PYTHON_VERSION=$python_version" "$work_dir/bundle.env"

  case "$target" in
    windows-x64)
      [[ -f "$work_dir/install.bat" && -f "$work_dir/install.ps1" ]]
      [[ -f "$work_dir/payload/uv/uv.exe" ]]
      ;;
    linux-x64-glibc)
      [[ -f "$work_dir/install.sh" ]]
      bash -n "$work_dir/install.sh"
      [[ -x "$work_dir/payload/uv/uv" ]]
      ;;
    *)
      echo "$archive: unsupported target in manifest: $target" >&2
      exit 1
      ;;
  esac

  python_archive="$(find "$work_dir/payload/python-build-standalone/releases/download" -type f | head -n 1)"
  [[ -n "$python_archive" && -s "$python_archive" ]]
  printf '%s: valid (%s, Python %s)\n' "$archive" "$target" "$python_version"
  rm -rf -- "$work_dir"
  trap - EXIT
done

