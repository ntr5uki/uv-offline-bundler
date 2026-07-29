#!/usr/bin/env bash
set -euo pipefail

if (($# != 1)); then
  echo "Usage: $0 uv-python-VERSION-linux-x64-glibc.zip" >&2
  exit 1
fi

archive="$1"
[[ -f "$archive" ]] || { echo "Bundle not found: $archive" >&2; exit 1; }

work_dir="$(mktemp -d "${TMPDIR:-/tmp}/uv-linux-install-test.XXXXXXXX")"
trap 'rm -rf -- "$work_dir"' EXIT
case_dir="$work_dir/case with spaces"
mkdir -p "$case_dir/bundle" "$case_dir/home"
unzip -q "$archive" -d "$case_dir/bundle"

HOME="$case_dir/home" \
XDG_CACHE_HOME="$case_dir/home/.cache" \
XDG_DATA_HOME="$case_dir/home/.local/share" \
XDG_CONFIG_HOME="$case_dir/home/.config" \
bash "$case_dir/bundle/install.sh"

uv_bin="$case_dir/home/.local/bin/uv"
[[ -x "$uv_bin" ]] || { echo "uv was not installed" >&2; exit 1; }
python_version="$(awk -F= '$1 == "PYTHON_VERSION" {print $2}' "$case_dir/bundle/bundle.env")"
python_bin="$(
  HOME="$case_dir/home" \
  XDG_CACHE_HOME="$case_dir/home/.cache" \
  XDG_DATA_HOME="$case_dir/home/.local/share" \
  XDG_CONFIG_HOME="$case_dir/home/.config" \
  "$uv_bin" python find "$python_version" --managed-python
)"
actual="$("$python_bin" -c 'import platform; print(platform.python_version())')"
[[ "$actual" == "$python_version" ]]

# Move the archive away and prove the already-managed interpreter remains usable.
python_archive="$(find "$case_dir/bundle/payload/python-build-standalone/releases/download" -type f | head -n 1)"
mv "$python_archive" "$python_archive.unavailable"
HOME="$case_dir/home" \
XDG_CACHE_HOME="$case_dir/home/.cache" \
XDG_DATA_HOME="$case_dir/home/.local/share" \
XDG_CONFIG_HOME="$case_dir/home/.config" \
"$uv_bin" run --offline --no-project --python "$python_version" \
  python -c 'import platform; print(platform.python_version())' | grep -qx "$python_version"

printf 'Linux isolated offline installation test passed.\n'
