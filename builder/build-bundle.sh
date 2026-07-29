#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
ASTRAL_RELEASE_BASE="${UV_BUNDLER_ASTRAL_BASE_URL:-https://releases.astral.sh}"

PYTHON_REQUEST=""
TARGET=""
OUTPUT_DIR="$REPO_ROOT/dist/uv-offline"
CACHE_DIR="${UV_BUNDLER_CACHE_DIR:-$REPO_ROOT/.cache/downloads}"
UV_VERSION=""
ASSUME_YES=0
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage:
  build-bundle.sh [options]

Options:
  --python VERSION       CPython request, e.g. 3.12 or 3.12.13
  --target TARGET        windows-x64, linux-x64-glibc, or all
  --output DIR           output directory (default: dist/uv-offline)
  --uv-version VERSION   uv version to bundle (default: installed uv version)
  --yes                  skip the final confirmation
  --dry-run              resolve versions and URLs without downloading
  -h, --help             show this help

Environment:
  UV_BUNDLER_ASTRAL_BASE_URL  replace https://releases.astral.sh
  UV_BUNDLER_CACHE_DIR        persistent download cache directory
  HTTPS_PROXY / HTTP_PROXY   honored by curl
EOF
}

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

info() {
  printf '[INFO] %s\n' "$*"
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || die "Required command not found: $1"
}

parse_args() {
  while (($# > 0)); do
    case "$1" in
      --python)
        (($# >= 2)) || die "Missing value after --python"
        PYTHON_REQUEST="$2"
        shift 2
        ;;
      --target)
        (($# >= 2)) || die "Missing value after --target"
        TARGET="$2"
        shift 2
        ;;
      --output)
        (($# >= 2)) || die "Missing value after --output"
        OUTPUT_DIR="$2"
        shift 2
        ;;
      --uv-version)
        (($# >= 2)) || die "Missing value after --uv-version"
        UV_VERSION="${2#v}"
        shift 2
        ;;
      --yes)
        ASSUME_YES=1
        shift
        ;;
      --dry-run)
        DRY_RUN=1
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "Unknown option: $1"
        ;;
    esac
  done
}

validate_inputs() {
  [[ "$PYTHON_REQUEST" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || \
    die "Python version must look like 3.12 or 3.12.13: $PYTHON_REQUEST"

  case "$TARGET" in
    windows-x64|linux-x64-glibc|all) ;;
    *) die "Target must be windows-x64, linux-x64-glibc, or all: $TARGET" ;;
  esac

  [[ "$UV_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]] || \
    die "Invalid uv version: $UV_VERSION"
}

text_prompt() {
  local value
  if [[ -z "$PYTHON_REQUEST" ]]; then
    read -r -p "Python version [3.12]: " value
    PYTHON_REQUEST="${value:-3.12}"
  fi
  if [[ -z "$TARGET" ]]; then
    read -r -p "Target (windows-x64/linux-x64-glibc/all) [all]: " value
    TARGET="${value:-all}"
  fi
  read -r -p "Output directory [$OUTPUT_DIR]: " value
  OUTPUT_DIR="${value:-$OUTPUT_DIR}"
}

tui_prompt() {
  local value selections
  value="$(whiptail --title "uv offline bundler" \
    --inputbox "CPython 版本（例如 3.12 或 3.12.13）" 10 68 "3.12" \
    3>&1 1>&2 2>&3)" || exit 130
  PYTHON_REQUEST="$value"

  selections="$(whiptail --title "选择客户平台" --checklist \
    "空格选择，回车确认" 15 72 4 \
    windows-x64 "Windows x64" ON \
    linux-x64-glibc "Linux x64 glibc" ON \
    3>&1 1>&2 2>&3)" || exit 130

  case "$selections" in
    *windows-x64*linux-x64-glibc*|*linux-x64-glibc*windows-x64*) TARGET="all" ;;
    *windows-x64*) TARGET="windows-x64" ;;
    *linux-x64-glibc*) TARGET="linux-x64-glibc" ;;
    *) die "At least one target must be selected" ;;
  esac

  value="$(whiptail --title "输出目录" \
    --inputbox "生成的 ZIP 保存到：" 10 78 "$OUTPUT_DIR" \
    3>&1 1>&2 2>&3)" || exit 130
  OUTPUT_DIR="$value"
}

confirm_build() {
  local summary
  summary="uv: $UV_VERSION
Python request: $PYTHON_REQUEST
Resolved Python: $RESOLVED_PYTHON_VERSION
Target: $TARGET
Output: $OUTPUT_DIR"

  printf '%s\n' "$summary"

  if ((ASSUME_YES)); then
    return 0
  fi
  if [[ -t 0 && -t 1 ]] && command -v whiptail >/dev/null 2>&1; then
    whiptail --title "确认构建" --yesno "$summary" 15 76 || exit 130
  else
    read -r -p "Continue? [y/N] " answer
    [[ "$answer" =~ ^[Yy]$ ]] || exit 130
  fi
}

download() {
  local url="$1" destination="$2" partial
  mkdir -p "$(dirname -- "$destination")"
  if [[ -s "$destination" ]]; then
    info "Using cached $(basename -- "$destination")"
    return
  fi
  partial="$destination.part"
  info "Downloading $url"
  curl --fail --location --retry 3 --retry-all-errors \
    --connect-timeout 20 --continue-at - --output "$partial" "$url"
  mv -- "$partial" "$destination"
}

uv_asset_url() {
  local triplet="$1" extension="$2"
  printf '%s/github/uv/releases/download/%s/uv-%s.%s' \
    "${ASTRAL_RELEASE_BASE%/}" "$UV_VERSION" "$triplet" "$extension"
}

prepare_resolver_uv() {
  local installed_version archive
  if command -v uv >/dev/null 2>&1; then
    installed_version="$(uv --version | awk '{print $2}')"
    if [[ "$installed_version" == "$UV_VERSION" ]]; then
      RESOLVER_UV="$(command -v uv)"
      return
    fi
  fi

  ((DRY_RUN == 0)) || die "--dry-run with --uv-version requires that exact uv version installed"
  archive="$CACHE_DIR/uv/$UV_VERSION/uv-x86_64-unknown-linux-gnu.tar.gz"
  download "$(uv_asset_url x86_64-unknown-linux-gnu tar.gz)" "$archive"
  mkdir -p "$WORK_DIR/resolver/extracted"
  tar -xzf "$archive" -C "$WORK_DIR/resolver/extracted"
  RESOLVER_UV="$(find "$WORK_DIR/resolver/extracted" -type f -name uv -perm -u+x -print -quit)"
  [[ -n "$RESOLVER_UV" ]] || die "uv executable not found in resolver archive"
}

resolve_python() {
  local downloads_json
  downloads_json="$WORK_DIR/python-downloads.json"
  UV_CACHE_DIR="$WORK_DIR/uv-cache" "$RESOLVER_UV" python list "$PYTHON_REQUEST" \
    --all-versions --all-platforms --all-arches --only-downloads \
    --output-format json > "$downloads_json"

  [[ "$(jq 'length' "$downloads_json")" -gt 0 ]] || \
    die "No CPython download found for request: $PYTHON_REQUEST"

  RESOLVED_PYTHON_VERSION="$(jq -r '
    map(select(.implementation == "cpython" and .variant == "default"))
    | sort_by(.version_parts.major, .version_parts.minor, .version_parts.patch)
    | last | .version // empty
  ' "$downloads_json")"
  [[ -n "$RESOLVED_PYTHON_VERSION" ]] || die "Could not resolve CPython version"

  PYTHON_DOWNLOADS_JSON="$downloads_json"
}

python_record() {
  local target="$1"
  case "$target" in
    windows-x64)
      jq -c --arg version "$RESOLVED_PYTHON_VERSION" '
        map(select(
          .version == $version and .implementation == "cpython" and
          .variant == "default" and .os == "windows" and
          .arch == "x86_64"
        )) | first // empty
      ' "$PYTHON_DOWNLOADS_JSON"
      ;;
    linux-x64-glibc)
      jq -c --arg version "$RESOLVED_PYTHON_VERSION" '
        map(select(
          .version == $version and .implementation == "cpython" and
          .variant == "default" and .os == "linux" and
          .arch == "x86_64" and .libc == "gnu"
        )) | first // empty
      ' "$PYTHON_DOWNLOADS_JSON"
      ;;
  esac
}

extract_build_and_filename() {
  local url="$1" path
  path="${url#*/releases/download/}"
  [[ "$path" != "$url" && "$path" == */* ]] || die "Unexpected Python URL: $url"
  PYTHON_BUILD="${path%%/*}"
  PYTHON_FILENAME="${path#*/}"
  PYTHON_FILENAME="${PYTHON_FILENAME//%2B/+}"
  PYTHON_FILENAME="${PYTHON_FILENAME//%2b/+}"
}

copy_templates() {
  local target="$1" package_dir="$2"
  case "$target" in
    windows-x64)
      cp "$REPO_ROOT/templates/windows/install.bat" "$package_dir/install.bat"
      cp "$REPO_ROOT/templates/windows/install.ps1" "$package_dir/install.ps1"
      ;;
    linux-x64-glibc)
      cp "$REPO_ROOT/templates/linux/install.sh" "$package_dir/install.sh"
      chmod +x "$package_dir/install.sh"
      ;;
  esac
}

normalize_uv_payload() {
  local target="$1" source_dir="$2" payload_dir="$3" name expected source
  mkdir -p "$payload_dir"
  case "$target" in
    windows-x64)
      for name in uv.exe uvx.exe uvw.exe; do
        expected="$payload_dir/$name"
        source="$(find "$source_dir" \( -type f -o -type l \) -name "$name" -print -quit)"
        [[ -n "$source" ]] && cp -L -- "$source" "$expected"
      done
      ;;
    linux-x64-glibc)
      for name in uv; do
        expected="$payload_dir/$name"
        source="$(find "$source_dir" \( -type f -o -type l \) -name "$name" -print -quit)"
        [[ -n "$source" ]] && cp -L -- "$source" "$expected"
        [[ -f "$expected" ]] && chmod +x "$expected"
      done
      ;;
  esac
}

write_metadata() {
  local target="$1" package_dir="$2" python_url="$3"
  cat > "$package_dir/bundle.env" <<EOF
UV_VERSION=$UV_VERSION
PYTHON_VERSION=$RESOLVED_PYTHON_VERSION
TARGET=$target
PYTHON_BUILD=$PYTHON_BUILD
PYTHON_ARCHIVE=$PYTHON_FILENAME
EOF

  jq -n \
    --arg schema_version "1" \
    --arg uv_version "$UV_VERSION" \
    --arg python_version "$RESOLVED_PYTHON_VERSION" \
    --arg python_build "$PYTHON_BUILD" \
    --arg python_archive "$PYTHON_FILENAME" \
    --arg python_source_url "$python_url" \
    --arg target "$target" \
    '{
      schema_version: ($schema_version | tonumber),
      uv_version: $uv_version,
      python: {
        implementation: "cpython",
        version: $python_version,
        build: $python_build,
        archive: $python_archive,
        source_url: $python_source_url
      },
      target: $target
    }' > "$package_dir/manifest.json"

  cat > "$package_dir/README.txt" <<EOF
uv + CPython 离线安装包

目标平台：$target
uv 版本：$UV_VERSION
CPython 版本：$RESOLVED_PYTHON_VERSION

Windows：双击 install.bat。
Linux：在终端执行 bash install.sh。

安装器无需管理员权限。Python 将由 uv 安装到标准 managed Python 目录，
不会直接解压到系统目录，也不会创建无版本号的 python/python3 命令。
安装完成后请重新打开终端，再执行 uv --version。
EOF

  (
    cd "$package_dir"
    find . -type f ! -name SHA256SUMS -print0 \
      | LC_ALL=C sort -z \
      | xargs -0 sha256sum > SHA256SUMS
  )
}

package_target() {
  local target="$1" record python_url uv_url uv_archive package_dir mirror_dir archive_path output_zip uv_extract_dir
  record="$(python_record "$target")"
  [[ -n "$record" && "$record" != "null" ]] || \
    die "No matching Python asset for $target and $RESOLVED_PYTHON_VERSION"
  python_url="$(jq -r '.url' <<< "$record")"
  extract_build_and_filename "$python_url"

  if [[ "$target" == "windows-x64" ]]; then
    uv_url="$(uv_asset_url x86_64-pc-windows-msvc zip)"
    uv_archive="$CACHE_DIR/uv/$UV_VERSION/uv-x86_64-pc-windows-msvc.zip"
  else
    uv_url="$(uv_asset_url x86_64-unknown-linux-gnu tar.gz)"
    uv_archive="$CACHE_DIR/uv/$UV_VERSION/uv-x86_64-unknown-linux-gnu.tar.gz"
  fi

  info "$target uv: $uv_url"
  info "$target Python: $python_url"
  if ((DRY_RUN)); then
    return
  fi

  package_dir="$WORK_DIR/packages/$target"
  mirror_dir="$package_dir/payload/python-build-standalone/releases/download/$PYTHON_BUILD"
  uv_extract_dir="$WORK_DIR/extracted-uv/$target"
  mkdir -p "$package_dir/payload/uv" "$mirror_dir" "$uv_extract_dir"

  download "$uv_url" "$uv_archive"
  if [[ "$target" == "windows-x64" ]]; then
    unzip -q "$uv_archive" -d "$uv_extract_dir"
  else
    tar -xzf "$uv_archive" -C "$uv_extract_dir"
  fi

  archive_path="$CACHE_DIR/python/$PYTHON_BUILD/$PYTHON_FILENAME"
  download "$python_url" "$archive_path"
  cp -- "$archive_path" "$mirror_dir/$PYTHON_FILENAME"

  normalize_uv_payload "$target" "$uv_extract_dir" "$package_dir/payload/uv"

  case "$target" in
    windows-x64)
      [[ -f "$package_dir/payload/uv/uv.exe" ]] || die "uv.exe missing from Windows archive"
      ;;
    linux-x64-glibc)
      [[ -x "$package_dir/payload/uv/uv" ]] || die "uv missing from Linux archive"
      ;;
  esac

  copy_templates "$target" "$package_dir"
  write_metadata "$target" "$package_dir" "$python_url"

  mkdir -p "$OUTPUT_DIR"
  output_zip="$OUTPUT_DIR/uv-python-$RESOLVED_PYTHON_VERSION-$target.zip"
  rm -f "$output_zip"
  (
    cd "$package_dir"
    7z a -bd -tzip -mx=9 "$output_zip" . >/dev/null
  )
  info "Created $output_zip"
}

main() {
  parse_args "$@"

  require_command uv
  require_command jq
  require_command awk
  require_command find
  require_command realpath

  if [[ -z "$UV_VERSION" ]]; then
    UV_VERSION="$(uv --version | awk '{print $2}')"
  fi

  if [[ -z "$PYTHON_REQUEST" || -z "$TARGET" ]]; then
    if [[ -t 0 && -t 1 ]] && command -v whiptail >/dev/null 2>&1; then
      tui_prompt
    elif [[ -t 0 && -t 1 ]]; then
      text_prompt
    else
      die "--python and --target are required in non-interactive mode"
    fi
  fi
  validate_inputs
  OUTPUT_DIR="$(realpath -m -- "$OUTPUT_DIR")"
  CACHE_DIR="$(realpath -m -- "$CACHE_DIR")"

  if ((DRY_RUN == 0)); then
    require_command curl
    require_command tar
    require_command unzip
    require_command 7z
    require_command sha256sum
  fi

  WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/uv-offline-bundler.XXXXXXXX")"
  trap 'rm -rf -- "$WORK_DIR"' EXIT

  prepare_resolver_uv
  resolve_python
  confirm_build

  case "$TARGET" in
    windows-x64) package_target windows-x64 ;;
    linux-x64-glibc) package_target linux-x64-glibc ;;
    all)
      package_target windows-x64
      package_target linux-x64-glibc
      ;;
  esac

  if ((DRY_RUN)); then
    info "Dry run complete; no files were downloaded or written."
  else
    info "All requested bundles were created successfully."
  fi
}

main "$@"
