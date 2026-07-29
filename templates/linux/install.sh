#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$ROOT_DIR/bundle.env"

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

[[ -f "$ENV_FILE" ]] || die "bundle.env not found"

UV_VERSION=""
PYTHON_VERSION=""
TARGET=""
while IFS='=' read -r key value; do
  case "$key" in
    UV_VERSION) UV_VERSION="$value" ;;
    PYTHON_VERSION) PYTHON_VERSION="$value" ;;
    TARGET) TARGET="$value" ;;
  esac
done < "$ENV_FILE"

[[ "$TARGET" == "linux-x64-glibc" ]] || die "This bundle is not for Linux x64 glibc"
[[ "$UV_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]] || die "Invalid uv version in bundle.env"
[[ "$PYTHON_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Invalid Python version in bundle.env"
command -v sha256sum >/dev/null 2>&1 || die "sha256sum is required"

printf '[1/5] Verifying bundle files...\n'
(
  cd "$ROOT_DIR"
  sha256sum -c --quiet SHA256SUMS
) || die "SHA-256 verification failed"

BIN_DIR="${XDG_BIN_HOME:-$HOME/.local/bin}"
PAYLOAD_UV="$ROOT_DIR/payload/uv"
mkdir -p "$BIN_DIR"

printf '[2/5] Installing uv %s into %s...\n' "$UV_VERSION" "$BIN_DIR"
BACKUP_DIR=""
for source in "$PAYLOAD_UV"/uv "$PAYLOAD_UV"/uvx; do
  [[ -e "$source" ]] || continue
  name="$(basename -- "$source")"
  destination="$BIN_DIR/$name"
  if [[ -e "$destination" ]] && ! cmp -s "$source" "$destination"; then
    if [[ -z "$BACKUP_DIR" ]]; then
      BACKUP_DIR="$BIN_DIR/.uv-offline-backup-$(date +%Y%m%d%H%M%S)"
      mkdir -p "$BACKUP_DIR"
    fi
    cp -p -- "$destination" "$BACKUP_DIR/$name"
  fi
  install -m 0755 "$source" "$destination"
done

# uvx is an alias of uv on Unix. Keep one binary in the bundle and create the alias here.
UVX_DESTINATION="$BIN_DIR/uvx"
if [[ -e "$UVX_DESTINATION" || -L "$UVX_DESTINATION" ]]; then
  if [[ ! -L "$UVX_DESTINATION" || "$(readlink -- "$UVX_DESTINATION")" != "uv" ]]; then
    if [[ -z "$BACKUP_DIR" ]]; then
      BACKUP_DIR="$BIN_DIR/.uv-offline-backup-$(date +%Y%m%d%H%M%S)"
      mkdir -p "$BACKUP_DIR"
    fi
    if [[ -L "$UVX_DESTINATION" ]]; then
      cp -P -- "$UVX_DESTINATION" "$BACKUP_DIR/uvx"
    else
      cp -p -- "$UVX_DESTINATION" "$BACKUP_DIR/uvx"
    fi
  fi
fi
ln -sfn -- uv "$UVX_DESTINATION"

UV_BIN="$BIN_DIR/uv"
[[ -x "$UV_BIN" ]] || die "uv executable was not installed"
actual_uv_version="$("$UV_BIN" --version | awk '{print $2}')"
[[ "$actual_uv_version" == "$UV_VERSION" ]] || \
  die "Installed uv version is $actual_uv_version, expected $UV_VERSION"

MIRROR_DIR="$ROOT_DIR/payload/python-build-standalone/releases/download"
[[ -d "$MIRROR_DIR" ]] || die "Python mirror directory is missing"
MIRROR_URL="file://$MIRROR_DIR"

printf '[3/5] Installing uv-managed CPython %s from the local bundle...\n' "$PYTHON_VERSION"
"$UV_BIN" python install "$PYTHON_VERSION" --mirror "$MIRROR_URL"

printf '[4/5] Updating the user shell PATH...\n'
"$UV_BIN" python update-shell || \
  printf 'WARNING: Could not update shell configuration automatically. Add %s to PATH manually.\n' "$BIN_DIR" >&2

printf '[5/5] Verifying the managed Python installation...\n'
PYTHON_BIN="$("$UV_BIN" python find "$PYTHON_VERSION" --managed-python)"
[[ -x "$PYTHON_BIN" ]] || die "uv could not find the installed managed Python"
actual_python_version="$("$PYTHON_BIN" -c 'import platform; print(platform.python_version())')"
[[ "$actual_python_version" == "$PYTHON_VERSION" ]] || \
  die "Installed Python version is $actual_python_version, expected $PYTHON_VERSION"

printf '\nInstallation completed successfully.\n'
printf 'uv: %s\n' "$("$UV_BIN" --version)"
printf 'Python: %s (%s)\n' "$actual_python_version" "$PYTHON_BIN"
printf 'Open a new terminal, then run: uv --version\n'
if [[ -n "$BACKUP_DIR" ]]; then
  printf 'Previous uv executables were backed up to: %s\n' "$BACKUP_DIR"
fi
