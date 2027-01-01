#!/usr/bin/env bash
#
# ZTZT installer and manager.
#
# First install (from a GitHub Release):
#   curl -fsSL https://github.com/yuxinyu6626/ZTZT/releases/latest/download/install-ztzt.sh | sudo bash
#
# After installation the same script is available as /usr/local/bin/ztzt:
#   sudo ztzt install
#   sudo ztzt upgrade [version|latest]
#   sudo ztzt reset-password
#   sudo ztzt uninstall [--purge]
#
set -Eeuo pipefail
umask 077

VERSION="V1.0.0.2"
REPO="yuxinyu6626/ZTZT"
GITHUB_BASE="https://github.com/${REPO}"
RELEASE_BASE_URL="${GITHUB_BASE}/releases/download/${VERSION}"
LATEST_DOWNLOAD_URL="${GITHUB_BASE}/releases/latest/download"
TAR_NAME="ZTZT-${VERSION}.tar.gz"
DEFAULT_TAR_URL="${RELEASE_BASE_URL}/${TAR_NAME}"
DEFAULT_TAR_SHA256="6eeda767fa2498b34a5eac6c500849c9c1f2f6deffda717120ac9102183ac147"
DEFAULT_TAR_SIZE="45083068"

# Third-party GitHub download mirrors. The downloaded tar is always verified
# against DEFAULT_TAR_SHA256 before installation.
MIRROR_PREFIXES=(
  "https://gh-proxy.com/"
  "https://ghproxy.net/"
  "https://ghfast.top/"
)

MANAGER_PATH="/usr/local/bin/ztzt"
CONFIG_DIR="/etc/ztzt"
CONFIG_FILE="/etc/ztzt/ztzt.conf"
APT_LOG="/var/log/ztzt-install-apt.log"

DATA_DIR="/opt/ztzt"
CONTAINER_NAME="ztzt"
HTTP_PORT="3443"
ZT_PORT="9994"
TZ_NAME="Asia/Shanghai"

# Saved manager settings, then environment, then command-line options override.
if [ -r "$CONFIG_FILE" ]; then
  # shellcheck disable=SC1090
  . "$CONFIG_FILE"
fi
[ -n "${ZTNCUI_DATA_DIR:-}" ] && DATA_DIR="$ZTNCUI_DATA_DIR"
[ -n "${ZTNCUI_CONTAINER_NAME:-}" ] && CONTAINER_NAME="$ZTNCUI_CONTAINER_NAME"
[ -n "${ZTNCUI_HTTP_PORT:-}" ] && HTTP_PORT="$ZTNCUI_HTTP_PORT"
[ -n "${ZTNCUI_ZT_PORT:-}" ] && ZT_PORT="$ZTNCUI_ZT_PORT"
[ -n "${ZTNCUI_TZ:-}" ] && TZ_NAME="$ZTNCUI_TZ"

IMAGE="${ZTNCUI_IMAGE:-}"
IMAGE_TAR="${ZTNCUI_IMAGE_TAR:-}"
IMAGE_TAR_URL="${ZTNCUI_IMAGE_TAR_URL:-}"
IMAGE_TAR_SHA256="${ZTNCUI_IMAGE_TAR_SHA256:-}"

ACTION="install"
LATEST=0
UPGRADE=0
NO_PULL=0
NO_MIRROR=0
PURGE=0
ASSUME_YES=0
TARGET_VERSION=""
EXTRA_ARGS=()

STARTED_CONTAINER=0
INSTALL_COMMITTED=0
PASSWD_PREEXISTED=0
PASSWD_CREATED=0
MANAGER_INSTALLED=0
TEMP_TAR=""
TARGET_INSTALLER_TMP=""
CURL_PID=""
BOOTSTRAP_SECRET_FILE=""
INITIAL_PASSWORD=""
APT_LOG_READY=0
SOURCE_LIST=""

cleanup() {
  set +e
  if [ -n "${CURL_PID:-}" ] && kill -0 "$CURL_PID" 2>/dev/null; then
    kill "$CURL_PID" 2>/dev/null
  fi
  if [ -n "${BOOTSTRAP_SECRET_FILE:-}" ]; then
    rm -f -- "$BOOTSTRAP_SECRET_FILE"
  fi
  if [ "${STARTED_CONTAINER:-0}" -eq 1 ] && [ "${INSTALL_COMMITTED:-0}" -ne 1 ]; then
    docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1
  fi
  if [ "${ACTION:-}" = "install" ] && [ "${INSTALL_COMMITTED:-0}" -ne 1 ] && [ "${PASSWD_CREATED:-0}" -eq 1 ] && [ -n "${DATA_DIR:-}" ]; then
    rm -f -- "$DATA_DIR/etc/passwd" 2>/dev/null
  fi
  [ -n "${TEMP_TAR:-}" ] && rm -f -- "$TEMP_TAR"
  [ -n "${TARGET_INSTALLER_TMP:-}" ] && rm -f -- "$TARGET_INSTALLER_TMP"
}
trap cleanup EXIT

log() { printf '[ztzt-install] %s\n' "$*"; }
warn() { printf '[ztzt-install] WARNING: %s\n' "$*" >&2; }
die() { printf '[ztzt-install] ERROR: %s\n' "$*" >&2; exit 1; }
mgr_log() { printf '[ztzt] %s\n' "$*"; }
step() {
  if [ "$1" != "1" ]; then
    printf '\n'
  fi
  printf '[%s/5] %s\n' "$1" "$2"
}
note() { printf '      %s\n' "$*"; }

usage() {
  cat <<'EOF'
用法：
  sudo ztzt install [选项]                       安装或重新安装
  sudo ztzt install --last                       安装 GitHub 最新版
  sudo ztzt upgrade [版本号|latest]              升级到最新版或指定版本
  sudo ztzt upgrade --last                       升级到 GitHub 最新版
  sudo ztzt reset-password                       重置管理员密码
  sudo ztzt uninstall [--purge]                  卸载容器和镜像（默认保留数据）
  sudo ztzt version                              显示版本

首次在空白服务器上安装：
  curl -fsSL https://github.com/yuxinyu6626/ZTZT/releases/latest/download/install-ztzt.sh | sudo bash

安装选项：
  --last, --latest       安装/升级 GitHub 最新正式版（也支持直接写 last）
  --image REPO:TAG       使用本机镜像或从镜像仓库拉取
  --image-tar PATH       使用本地 docker save tar
  --image-tar-url URL    从 URL 下载镜像 tar
  --tar-sha256 HEX       校验镜像 tar 的 SHA-256
  --no-pull              不执行 docker pull（镜像已在本机时）
  --no-mirror            不使用第三方下载镜像，只直连 GitHub
  --data-dir PATH        数据目录，默认 /opt/ztzt
  --container-name NAME  容器名，默认 ztzt
  --http-port PORT       面板 HTTP 端口，默认 3443
  --zt-port PORT         ZeroTier UDP/TCP 端口，默认 9994
  --upgrade              兼容旧用法：容器存在时保留数据重建
  --purge                仅配合 uninstall：删除数据目录和管理命令
  --yes, -y              仅配合 uninstall：跳过确认（谨慎使用）
  -h, --help             显示本帮助

示例：
  sudo ztzt upgrade
  sudo ztzt upgrade V1.0.0.2
  sudo ztzt install --image-tar /path/to/ZTZT-V1.0.0.2.tar.gz
  sudo ztzt reset-password
  sudo ztzt uninstall
  sudo ztzt uninstall --purge

管理配置保存在 /etc/ztzt/ztzt.conf（仅 root 可读）。
EOF
}

version() { printf 'ZTZT %s\n' "$VERSION"; }

validate_port() {
  local name="$1" value="$2"
  case "$value" in
    ''|*[!0-9]*) die "$name 必须是数字端口：$value" ;;
  esac
  [ "$value" -ge 1 ] && [ "$value" -le 65535 ] || die "$name 超出端口范围：$value"
}

init_apt_log() {
  if [ "$APT_LOG_READY" -eq 0 ]; then
    mkdir -p "$(dirname "$APT_LOG")"
    : > "$APT_LOG"
    chmod 600 "$APT_LOG" 2>/dev/null || true
    APT_LOG_READY=1
  fi
}

ensure_curl() {
  command -v curl >/dev/null 2>&1 && return 0
  init_apt_log
  log "未找到 curl，正在安装..."
  if command -v apt-get >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -y >>"$APT_LOG" 2>&1 || die "curl 安装失败，详细日志：$APT_LOG"
    apt-get install -y --no-install-recommends ca-certificates curl >>"$APT_LOG" 2>&1 || \
      die "curl 安装失败，详细日志：$APT_LOG"
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y curl ca-certificates >>"$APT_LOG" 2>&1 || die "curl 安装失败，详细日志：$APT_LOG"
  elif command -v yum >/dev/null 2>&1; then
    yum install -y curl ca-certificates >>"$APT_LOG" 2>&1 || die "curl 安装失败，详细日志：$APT_LOG"
  else
    die "需要 curl 检查服务就绪，但未找到支持的包管理器"
  fi
  command -v curl >/dev/null 2>&1 || die "curl 安装失败，详细日志：$APT_LOG"
}

install_docker() {
  if command -v docker >/dev/null 2>&1; then
    return 0
  fi
  init_apt_log
  if command -v apt-get >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -y >>"$APT_LOG" 2>&1 || die "Docker 安装失败，详细日志：$APT_LOG"
    apt-get install -y --no-install-recommends ca-certificates curl docker.io >>"$APT_LOG" 2>&1 || \
      die "Docker 安装失败，详细日志：$APT_LOG"
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y docker curl ca-certificates >>"$APT_LOG" 2>&1 || die "Docker 安装失败，详细日志：$APT_LOG"
  elif command -v yum >/dev/null 2>&1; then
    yum install -y docker curl ca-certificates >>"$APT_LOG" 2>&1 || die "Docker 安装失败，详细日志：$APT_LOG"
  else
    die "未找到支持的包管理器（apt-get/dnf/yum），请先手动安装 Docker"
  fi
  command -v docker >/dev/null 2>&1 || die "Docker 安装失败，详细日志：$APT_LOG"

  if command -v systemctl >/dev/null 2>&1; then
    systemctl enable --now docker >>"$APT_LOG" 2>&1 || systemctl start docker >>"$APT_LOG" 2>&1 || true
  else
    service docker start >>"$APT_LOG" 2>&1 || true
  fi
  local i
  for i in $(seq 1 25); do
    docker info >/dev/null 2>&1 && return 0
    sleep 1
  done
  die "Docker 已安装但守护进程未启动，详细日志：$APT_LOG"
}

start_docker_if_needed() {
  if docker info >/dev/null 2>&1; then
    return 0
  fi
  if command -v systemctl >/dev/null 2>&1; then
    systemctl start docker >/dev/null 2>&1 || true
  elif command -v service >/dev/null 2>&1; then
    service docker start >/dev/null 2>&1 || true
  fi
  sleep 1
  docker info >/dev/null 2>&1
}

check_tun() {
  if [ ! -c /dev/net/tun ]; then
    if command -v modprobe >/dev/null 2>&1; then
      modprobe tun >/dev/null 2>&1 || true
    fi
    [ -c /dev/net/tun ] || die "缺少 /dev/net/tun，主机内核需要支持并启用 TUN/TAP"
  fi
}

port_in_use() {
  local proto="$1" port="$2"
  if command -v ss >/dev/null 2>&1; then
    if [ "$proto" = "tcp" ]; then
      ss -H -lnt 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]${port}$"
    else
      ss -H -lnu 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]${port}$"
    fi
    return $?
  fi
  if command -v netstat >/dev/null 2>&1; then
    if [ "$proto" = "tcp" ]; then
      netstat -lnt 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]${port}$"
    else
      netstat -lnu 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]${port}$"
    fi
    return $?
  fi
  warn "未找到 ss/netstat，无法检查端口 $port 是否被占用"
  return 1
}

generate_password() {
  local raw
  if command -v openssl >/dev/null 2>&1; then
    raw="$(openssl rand -hex 12)" || die "无法生成随机密码"
  else
    raw="$(od -An -N12 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')" || die "无法生成随机密码"
  fi
  [ "${#raw}" -eq 24 ] || die "无法生成随机密码"
  printf '%s' "$raw" | sed 's/\(.\{4\}\)/\1-/g; s/-$//'
}

format_mb() {
  local bytes="${1:-0}"
  local mb10=$(( bytes * 10 / 1048576 ))
  printf '%d.%d MB' $(( mb10 / 10 )) $(( mb10 % 10 ))
}

format_mb_number() {
  local bytes="${1:-0}"
  local mb10=$(( bytes * 10 / 1048576 ))
  printf '%d.%d' $(( mb10 / 10 )) $(( mb10 % 10 ))
}

format_rate() {
  local bps="${1:-0}"
  if [ "$bps" -ge 1048576 ]; then
    local tenths=$(( bps * 10 / 1048576 ))
    printf '%d.%d MB/s' $(( tenths / 10 )) $(( tenths % 10 ))
  else
    printf '%d KB/s' $(( bps / 1024 ))
  fi
}

format_eta() {
  local seconds="${1:-0}"
  if [ "$seconds" -ge 60 ]; then
    printf '%d 分 %d 秒' $(( seconds / 60 )) $(( seconds % 60 ))
  else
    printf '%d 秒' "$seconds"
  fi
}

print_progress() {
  local size="$1" total="$2" bps="$3" tty="$4"
  local line
  if [ "$total" -gt 0 ]; then
    local pct=$(( size * 100 / total ))
    [ "$pct" -le 100 ] || pct=100
    local filled=$(( pct * 24 / 100 ))
    local bar=""
    local i
    for ((i=0; i<filled; i++)); do bar="${bar}#"; done
    for ((i=filled; i<24; i++)); do bar="${bar}-"; done
    local remaining=$(( total - size ))
    local eta_text="--"
    if [ "$bps" -gt 0 ]; then
      eta_text="$(format_eta $(( remaining / bps )))"
    fi
    line=$(printf '[%s] %3d%% | %s/%s | %s | 剩余 %s' "$bar" "$pct" "$(format_mb_number "$size")" "$(format_mb "$total")" "$(format_rate "$bps")" "$eta_text")
  else
    line=$(printf '已下载 %s | %s' "$(format_mb "$size")" "$(format_rate "$bps")")
  fi
  if [ "$tty" -eq 1 ]; then
    printf '\r      %s\033[K' "$line"
  else
    printf '      %s\n' "$line"
  fi
}

get_url_size() {
  curl -fsSLI --max-time 20 "$1" 2>/dev/null | tr -d '\r' | awk 'tolower($1)=="content-length:" {size=$2} END {print size+0}'
}

download_with_progress() {
  local url="$1" dest="$2" total="${3:-0}"
  local errfile is_tty=0
  local start_time last_time last_size last_print now size elapsed delta speed bps elapsed_total rc err
  errfile="$(mktemp "${TMPDIR:-/tmp}/ztzt-curl.XXXXXX.log")"
  [ -t 1 ] && is_tty=1

  # No total download timeout. A stalled transfer (below 1 KB/s for 180 s) is
  # aborted so the caller can switch to the next source.
  curl -fsSL --retry 3 --connect-timeout 15 --speed-time 180 --speed-limit 1024 "$url" -o "$dest" 2>"$errfile" &
  CURL_PID=$!

  start_time=$(date +%s)
  last_time=$start_time
  last_size=0
  last_print=$start_time

  while kill -0 "$CURL_PID" 2>/dev/null; do
    size=$(stat -c%s "$dest" 2>/dev/null || echo 0)
    now=$(date +%s)
    if [ "$now" -gt "$last_time" ]; then
      elapsed=$(( now - last_time ))
      delta=$(( size - last_size ))
      bps=$(( delta / elapsed ))
      elapsed_total=$(( now - start_time ))
      if [ "$is_tty" -eq 1 ] || [ $(( now - last_print )) -ge 5 ]; then
        print_progress "$size" "$total" "$bps" "$is_tty"
        last_print=$now
      fi
      last_time=$now
      last_size=$size
    fi
    sleep 1
  done

  set +e
  wait "$CURL_PID"
  rc=$?
  set -e
  CURL_PID=""

  if [ "$rc" -ne 0 ]; then
    err="$(tail -n 1 "$errfile" 2>/dev/null || true)"
    rm -f "$errfile"
    if [ "$is_tty" -eq 1 ]; then
      printf '\n'
    fi
    warn "下载失败${err:+：$err}"
    return 1
  fi
  rm -f "$errfile"

  size=$(stat -c%s "$dest" 2>/dev/null || echo 0)
  elapsed_total=$(( $(date +%s) - start_time ))
  [ "$elapsed_total" -gt 0 ] || elapsed_total=1
  bps=$(( size / elapsed_total ))
  print_progress "$size" "$total" "$bps" "$is_tty"
  if [ "$is_tty" -eq 1 ]; then
    printf '\n'
  fi
}

verify_tar_sha() {
  local file="$1" expected="$2" actual
  expected="$(printf '%s' "$expected" | tr 'A-F' 'a-f')"
  case "$expected" in
    ''|*[!0-9a-f]*) die "--tar-sha256 必须是 64 位十六进制 SHA-256" ;;
  esac
  [ "${#expected}" -eq 64 ] || die "--tar-sha256 必须是 64 位十六进制 SHA-256"
  actual="$(sha256sum "$file" | awk '{print $1}')"
  [ "$actual" = "$expected" ] || \
    die "镜像 tar SHA-256 校验失败：期望 $expected，实际 $actual"
}

tar_sha_matches() {
  local file="$1" expected="$2" actual
  expected="$(printf '%s' "$expected" | tr 'A-F' 'a-f')"
  case "$expected" in
    ''|*[!0-9a-f]*) return 1 ;;
  esac
  [ "${#expected}" -eq 64 ] || return 1
  actual="$(sha256sum "$file" 2>/dev/null | awk '{print $1}')"
  [ "$actual" = "$expected" ]
}

url_speed_test() {
  local url="$1" result code rest bytes speed
  result="$(curl -sS -L --connect-timeout 3 --max-time 5 -r 0-262143 -o /dev/null \
    -w '%{http_code} %{size_download} %{speed_download}' "$url" 2>/dev/null || true)"
  code="${result%% *}"
  rest="${result#* }"
  bytes="${rest%% *}"
  speed="${rest#* }"
  bytes="${bytes%%.*}"
  speed="${speed%%.*}"
  case "$code" in
    200|206) ;;
    *) return 1 ;;
  esac
  [ "${bytes:-0}" -gt 0 ] || return 1
  printf '%s' "${speed:-0}"
}

test_sources() {
  local base="$1"
  local message="${2:-正在测试下载源速度（含第三方镜像，下载后校验 SHA-256）...}"
  local -a labels=("GitHub 直连")
  local -a urls=("$base")
  local prefix host i speed out=""
  if [ "$NO_MIRROR" -eq 0 ]; then
    for prefix in "${MIRROR_PREFIXES[@]}"; do
      host="${prefix#https://}"
      host="${host%/}"
      labels+=("$host")
      urls+=("${prefix}${base}")
    done
  fi
  note "$message"
  for i in "${!labels[@]}"; do
    if speed="$(url_speed_test "${urls[$i]}")"; then
      out+="${speed}"$'\t'"${labels[$i]}"$'\t'"${urls[$i]}"$'\n'
    fi
  done
  if [ -z "$out" ]; then
    SOURCE_LIST=""
    return 1
  fi
  SOURCE_LIST="$(printf '%s' "$out" | sort -t $'\t' -k1,1nr)"
  while IFS=$'\t' read -r speed label url; do
    [ -n "$label" ] || continue
    printf '      %s：%s\n' "$label" "$(format_rate "$speed")"
  done <<< "$SOURCE_LIST"
}

fetch_remote_sha() {
  local url="$1" sha
  sha="$(curl -fsSL --connect-timeout 8 --max-time 20 "$url" 2>/dev/null \
    | awk 'NF { print $1; exit }' || true)"
  sha="$(printf '%s' "$sha" | tr 'A-F' 'a-f')"
  case "$sha" in
    ''|*[!0-9a-f]*) return 1 ;;
  esac
  [ "${#sha}" -eq 64 ] || return 1
  printf '%s' "$sha"
}

download_script_with_failover() {
  local url="$1" dest="$2" expected="${3:-}" label="${4:-安装脚本}"
  local speed src_label src_url
  SOURCE_LIST=""
  if [ "$NO_MIRROR" -eq 0 ] && \
     test_sources "$url" "正在测试${label}下载源速度（自动选择最快源）..."; then
    while IFS=$'\t' read -r speed src_label src_url; do
      [ -n "$src_url" ] || continue
      mgr_log "使用下载源：$src_label"
      rm -f "$dest"
      if curl -fsSL --retry 1 --connect-timeout 15 --speed-time 60 --speed-limit 512 \
        "$src_url" -o "$dest" 2>/dev/null; then
        if [ -z "$expected" ] || tar_sha_matches "$dest" "$expected"; then
          return 0
        fi
        mgr_log "下载源 $src_label 的${label}校验不通过，切换下一个源。"
      else
        mgr_log "下载源 $src_label 下载失败，切换下一个源。"
      fi
    done <<< "$SOURCE_LIST"
  fi
  mgr_log "使用下载源：GitHub 直连"
  rm -f "$dest"
  if curl -fsSL --retry 2 --connect-timeout 15 --speed-time 60 --speed-limit 512 \
    "$url" -o "$dest" 2>/dev/null; then
    if [ -n "$expected" ] && ! tar_sha_matches "$dest" "$expected"; then
      mgr_log "GitHub 直连的${label}校验不通过。"
      return 1
    fi
    return 0
  fi
  return 1
}

wait_for_panel() {
  local url="http://127.0.0.1:${HTTP_PORT}/modern/"
  local i
  for i in $(seq 1 90); do
    if curl -fsS --max-time 2 -o /dev/null "$url" 2>/dev/null; then
      return 0
    fi
    if ! docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "$CONTAINER_NAME"; then
      return 1
    fi
    sleep 1
  done
  return 1
}

write_config_file() {
  mkdir -p "$CONFIG_DIR"
  chmod 700 "$CONFIG_DIR"
  {
    printf 'DATA_DIR=%q\n' "$DATA_DIR"
    printf 'CONTAINER_NAME=%q\n' "$CONTAINER_NAME"
    printf 'HTTP_PORT=%q\n' "$HTTP_PORT"
    printf 'ZT_PORT=%q\n' "$ZT_PORT"
    printf 'TZ_NAME=%q\n' "$TZ_NAME"
    printf 'IMAGE_NAME=%q\n' "${IMAGE:-}"
  } > "$CONFIG_FILE"
  chmod 600 "$CONFIG_FILE"
}

install_manager_command() {
  local src="${BASH_SOURCE[0]:-}" tmp expected=""
  tmp="$(mktemp "${TMPDIR:-/tmp}/ztzt-manager.XXXXXX.sh")"
  if [ -n "$src" ] && [ -f "$src" ] && [ -r "$src" ] && head -n 1 "$src" 2>/dev/null | grep -q '^#!'; then
    cp -- "$src" "$tmp" || { rm -f "$tmp"; return 1; }
  else
    expected="$(fetch_remote_sha "${RELEASE_BASE_URL}/install-ztzt.sh.sha256" || true)"
    if ! download_script_with_failover \
      "${RELEASE_BASE_URL}/install-ztzt.sh" "$tmp" "$expected" "管理脚本"; then
      rm -f "$tmp"
      return 1
    fi
    if [ ! -s "$tmp" ] || ! head -n 1 "$tmp" | grep -q '^#!' || ! bash -n "$tmp" 2>/dev/null; then
      rm -f "$tmp"
      return 1
    fi
  fi
  mkdir -p "$(dirname "$MANAGER_PATH")"
  if install -m 755 "$tmp" "$MANAGER_PATH"; then
    rm -f "$tmp"
    return 0
  fi
  rm -f "$tmp"
  return 1
}

run_external_installer() {
  local target="$1"
  shift
  local url sha_url
  if [ "$target" = "latest" ]; then
    url="${LATEST_DOWNLOAD_URL}/install-ztzt.sh"
    sha_url="${LATEST_DOWNLOAD_URL}/install-ztzt.sh.sha256"
  else
    case "$target" in
      V*|[0-9]*) ;;
      *) die "无效的版本号：$target" ;;
    esac
    case "$target" in
      *[!A-Za-z0-9._-]*) die "无效的版本号：$target" ;;
    esac
    url="${GITHUB_BASE}/releases/download/${target}/install-ztzt.sh"
    sha_url="${GITHUB_BASE}/releases/download/${target}/install-ztzt.sh.sha256"
  fi
  TARGET_INSTALLER_TMP="$(mktemp "${TMPDIR:-/tmp}/ztzt-installer.XXXXXX.sh")"
  local expected=""
  expected="$(fetch_remote_sha "$sha_url" || true)"
  mgr_log "正在获取 ${target} 版安装脚本（自动选择最快下载源）..."
  if [ -z "$expected" ]; then
    mgr_log "未取得该版本的 SHA-256，下载后仍会检查脚本语法。"
  fi
  if ! download_script_with_failover "$url" "$TARGET_INSTALLER_TMP" "$expected" "安装脚本"; then
    die "无法获取 ${target} 版安装脚本，请检查网络或版本号"
  fi
  if [ ! -s "$TARGET_INSTALLER_TMP" ] || ! head -n 1 "$TARGET_INSTALLER_TMP" | grep -q '^#!' || \
     ! bash -n "$TARGET_INSTALLER_TMP" 2>/dev/null; then
    die "下载的安装脚本无效或已损坏"
  fi
  bash "$TARGET_INSTALLER_TMP" "$@"
}

get_public_ip() {
  local ip=""
  ip="$(curl -4 -fsS --max-time 5 https://api.ipify.org 2>/dev/null || true)"
  if [ -z "$ip" ]; then
    ip="$(curl -4 -fsS --max-time 5 https://ipv4.icanhazip.com 2>/dev/null || true)"
  fi
  ip="$(printf '%s' "$ip" | tr -d '[:space:]')"
  if [ -z "$ip" ]; then
    ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
  fi
  printf '%s' "$ip"
}

do_install() {
  validate_port "--http-port" "$HTTP_PORT"
  validate_port "--zt-port" "$ZT_PORT"
  [ "$HTTP_PORT" != "$ZT_PORT" ] || die "--http-port 和 --zt-port 不能使用同一个端口"

  step 1 "检查 Docker"
  if command -v docker >/dev/null 2>&1; then
    note "已找到 Docker，跳过安装。"
  else
    note "未检测到 Docker，正在安装（详细日志：$APT_LOG）"
    install_docker
    note "安装完成，已启动 Docker。"
  fi
  ensure_curl
  if ! start_docker_if_needed; then
    die "无法连接 Docker 守护进程"
  fi
  check_tun

  mkdir -p "$DATA_DIR"
  DATA_DIR="$(cd "$DATA_DIR" && pwd)"
  PASSWD_PREEXISTED=0
  if [ -s "$DATA_DIR/etc/passwd" ]; then
    PASSWD_PREEXISTED=1
  fi

  local container_exists=0
  if docker container inspect "$CONTAINER_NAME" >/dev/null 2>&1; then
    container_exists=1
  fi
  if [ "$container_exists" -eq 1 ] && [ "$UPGRADE" -ne 1 ]; then
    die "容器 $CONTAINER_NAME 已存在。升级请执行 sudo ztzt upgrade，或加 --upgrade"
  fi
  if [ "$container_exists" -eq 0 ]; then
    if port_in_use tcp "$HTTP_PORT"; then die "TCP 端口 $HTTP_PORT 已被占用"; fi
    if port_in_use udp "$ZT_PORT"; then die "UDP 端口 $ZT_PORT 已被占用"; fi
    if port_in_use tcp "$ZT_PORT"; then die "TCP 端口 $ZT_PORT 已被占用"; fi
  fi

  if [ -n "$IMAGE_TAR" ] && [ -n "$IMAGE_TAR_URL" ]; then
    die "不能同时提供 --image-tar 和 --image-tar-url"
  fi

  local download_size=""
  step 2 "下载镜像"
  if [ -n "$IMAGE_TAR" ]; then
    [ -f "$IMAGE_TAR" ] || die "找不到镜像 tar 文件：$IMAGE_TAR"
    note "来源：本地镜像 tar"
    note "文件：$IMAGE_TAR"
    download_size="$(stat -c%s "$IMAGE_TAR" 2>/dev/null || echo 0)"
    note "大小：$(format_mb "$download_size")"
  elif [ -n "$IMAGE_TAR_URL" ]; then
    download_size="$(get_url_size "$IMAGE_TAR_URL")"
    note "来源：镜像下载地址"
    if [ -n "$download_size" ] && [ "$download_size" -gt 0 ]; then
      note "大小：$(format_mb "$download_size")"
    else
      download_size=0
    fi
    if [ -z "$IMAGE_TAR_SHA256" ]; then
      warn "未提供 --tar-sha256，将跳过完整性校验"
    fi
    TEMP_TAR="$(mktemp "${TMPDIR:-/tmp}/ztzt-image.XXXXXX.tar.gz")"
    if ! download_with_progress "$IMAGE_TAR_URL" "$TEMP_TAR" "$download_size"; then
      die "镜像下载失败"
    fi
    IMAGE_TAR="$TEMP_TAR"
  elif [ -n "$IMAGE" ]; then
    note "来源：本机镜像/镜像仓库"
    note "镜像：$IMAGE"
    if [ "$NO_PULL" -eq 0 ]; then
      local pull_out
      if ! pull_out="$(docker pull "$IMAGE" 2>&1)"; then
        printf '%s\n' "$pull_out" >&2
        die "镜像拉取失败"
      fi
    else
      note "跳过拉取（--no-pull）"
    fi
  else
    IMAGE_TAR_SHA256="$DEFAULT_TAR_SHA256"
    download_size="$DEFAULT_TAR_SIZE"
    note "版本：ZTZT-${VERSION}"
    note "大小：$(format_mb "$DEFAULT_TAR_SIZE")"
    TEMP_TAR="$(mktemp "${TMPDIR:-/tmp}/ztzt-image.XXXXXX.tar.gz")"
    local auto_ok=0
    if [ "$NO_MIRROR" -eq 1 ]; then
      note "下载源：GitHub 直连（已禁用自动镜像）"
      if download_with_progress "$DEFAULT_TAR_URL" "$TEMP_TAR" "$DEFAULT_TAR_SIZE" && \
         tar_sha_matches "$TEMP_TAR" "$DEFAULT_TAR_SHA256"; then
        auto_ok=1
      fi
    else
      if test_sources "$DEFAULT_TAR_URL"; then
        local speed label url
        while IFS=$'\t' read -r speed label url; do
          [ -n "$url" ] || continue
          note "使用下载源：$label"
          rm -f "$TEMP_TAR"
          if download_with_progress "$url" "$TEMP_TAR" "$DEFAULT_TAR_SIZE" && \
             tar_sha_matches "$TEMP_TAR" "$DEFAULT_TAR_SHA256"; then
            auto_ok=1
            break
          fi
          warn "下载源 $label 失败或 SHA-256 校验不通过，切换下一个源..."
        done <<< "$SOURCE_LIST"
      else
        warn "下载源测速失败，回退 GitHub 直连"
      fi
      if [ "$auto_ok" -ne 1 ]; then
        note "使用下载源：GitHub 直连"
        rm -f "$TEMP_TAR"
        if download_with_progress "$DEFAULT_TAR_URL" "$TEMP_TAR" "$DEFAULT_TAR_SIZE" && \
           tar_sha_matches "$TEMP_TAR" "$DEFAULT_TAR_SHA256"; then
          auto_ok=1
        fi
      fi
    fi
    [ "$auto_ok" -eq 1 ] || die "所有下载源均失败"
    IMAGE_TAR="$TEMP_TAR"
  fi

  step 3 "校验并加载镜像"
  if [ -n "$IMAGE_TAR" ]; then
    if [ -n "$IMAGE_TAR_SHA256" ]; then
      verify_tar_sha "$IMAGE_TAR" "$IMAGE_TAR_SHA256"
      note "SHA-256 校验通过"
    fi
    local load_out
    if ! load_out="$(docker load -i "$IMAGE_TAR" 2>&1)"; then
      printf '%s\n' "$load_out" >&2
      die "镜像加载失败"
    fi
    if [ -z "$IMAGE" ]; then
      IMAGE="$(printf '%s\n' "$load_out" | sed -n 's/^Loaded image: //p' | tail -n 1)"
    fi
    [ -n "$IMAGE" ] || die "无法从镜像 tar 识别镜像名，请同时提供 --image"
    note "镜像加载成功：$IMAGE"
  else
    docker image inspect "$IMAGE" >/dev/null 2>&1 || die "找不到镜像：$IMAGE"
    note "镜像已就绪：$IMAGE"
  fi
  local platform
  platform="$(docker image inspect "$IMAGE" --format '{{.Os}}/{{.Architecture}}' 2>/dev/null || true)"
  [ "$platform" = "linux/amd64" ] || \
    die "镜像架构为 ${platform:-未知}，需要 linux/amd64"

  step 4 "启动容器"
  if [ "$container_exists" -eq 1 ]; then
    docker rm -f "$CONTAINER_NAME" >/dev/null || die "删除旧容器失败"
  fi
  mkdir -p "$DATA_DIR/one" "$DATA_DIR/etc" "$DATA_DIR/config" "$DATA_DIR/.bootstrap"
  chmod 700 "$DATA_DIR" "$DATA_DIR/one" "$DATA_DIR/etc" "$DATA_DIR/config" "$DATA_DIR/.bootstrap"

  if [ "$PASSWD_PREEXISTED" -eq 0 ]; then
    INITIAL_PASSWORD="$(generate_password)"
    PASSWD_CREATED=1
    BOOTSTRAP_SECRET_FILE="$DATA_DIR/.bootstrap/initial-admin-password"
    printf '%s' "$INITIAL_PASSWORD" > "$BOOTSTRAP_SECRET_FILE"
    chmod 600 "$BOOTSTRAP_SECRET_FILE"
    note "已生成随机管理员密码。"
  else
    rm -f "$DATA_DIR/.bootstrap/initial-admin-password"
    note "检测到已有数据，保留现有管理员密码。"
    note "未生成新的随机密码。"
  fi
  note "容器：$CONTAINER_NAME"

  local run_out
  if ! run_out="$(docker run -d \
    --name "$CONTAINER_NAME" \
    --restart unless-stopped \
    --network host \
    --cap-add NET_ADMIN \
    --device /dev/net/tun \
    -e "TZ=$TZ_NAME" \
    -e "ZT_PORT=$ZT_PORT" \
    -e "API_PORT=$HTTP_PORT" \
    -e "NODE_ENV=production" \
    -v "$DATA_DIR/one:/var/lib/zerotier-one" \
    -v "$DATA_DIR/etc:/app/ztncui/src/etc" \
    -v "$DATA_DIR/config:/app/config" \
    -v "$DATA_DIR/.bootstrap:/run/ztzt-bootstrap:ro" \
    "$IMAGE" 2>&1)"; then
    printf '%s\n' "$run_out" >&2
    die "容器启动失败"
  fi
  STARTED_CONTAINER=1

  step 5 "等待面板就绪"
  if ! wait_for_panel; then
    docker logs --tail 120 "$CONTAINER_NAME" >&2 2>/dev/null || true
    docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
    STARTED_CONTAINER=0
    die "面板未在 90 秒内就绪，安装失败"
  fi
  INSTALL_COMMITTED=1
  if [ -n "$BOOTSTRAP_SECRET_FILE" ]; then
    remove_secret="$BOOTSTRAP_SECRET_FILE"
    BOOTSTRAP_SECRET_FILE=""
    rm -f -- "$remove_secret"
  fi
  note "面板已就绪。"

  if ! write_config_file; then
    warn "管理配置写入失败：$CONFIG_FILE"
  fi
  if install_manager_command; then
    MANAGER_INSTALLED=1
  else
    warn "服务已安装，但管理命令安装失败：$MANAGER_PATH"
  fi

  local public_ip
  public_ip="$(get_public_ip || true)"
  local title
  if [ "$PASSWD_PREEXISTED" -eq 0 ]; then
    title="ZTZT ${VERSION} 安装完成"
  elif [ "$UPGRADE" -eq 1 ]; then
    title="ZTZT ${VERSION} 升级完成（数据已保留）"
  else
    title="ZTZT ${VERSION} 安装完成（数据已保留）"
  fi

  echo
  echo "===================================================================="
  echo "$title"
  echo "===================================================================="
  printf '  面板地址    %s\n' "http://${public_ip:-<服务器IP>}:${HTTP_PORT}/modern/"
  printf '  登录账号    admin\n'
  if [ "$PASSWD_PREEXISTED" -eq 0 ]; then
    printf '  初始密码    %s\n' "$INITIAL_PASSWORD"
  fi
  printf '  数据目录    %s\n' "$DATA_DIR"
  printf '  容器名称    %s\n' "$CONTAINER_NAME"
  echo
  if [ "$PASSWD_PREEXISTED" -eq 0 ]; then
    echo "  初始密码只显示这一次，首次登录后会强制要求修改。"
  else
    echo "  管理员密码未修改，未生成新的初始密码。"
  fi
  echo
  echo "--------------------------------------------------------------------"
  echo "请到服务器防火墙 / 云安全组放行入站端口"
  echo
  printf '  TCP %s    面板访问\n' "$HTTP_PORT"
  printf '  UDP %s    ZeroTier 数据面\n' "$ZT_PORT"
  echo
  printf '  不要对公网放行 TCP %s（ZeroTier 本机控制 API）。\n' "$ZT_PORT"
  echo
  echo "HTTPS 请自行使用 Nginx/Caddy 反向代理并配置证书。"
  echo
  echo "--------------------------------------------------------------------"
  if [ "$MANAGER_INSTALLED" -eq 1 ]; then
    echo "管理命令：/usr/local/bin/ztzt"
    echo "  sudo ztzt upgrade          升级到最新版（保留数据）"
    echo "  sudo ztzt reset-password   重置管理员密码"
    echo "  sudo ztzt uninstall        卸载（默认保留数据）"
  else
    echo "管理命令安装失败，请重新运行安装脚本。"
  fi
  echo "===================================================================="
}

do_reset_password() {
  command -v docker >/dev/null 2>&1 || die "未找到 Docker"
  if ! docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null | grep -qx true; then
    die "容器 $CONTAINER_NAME 未运行，无法重置密码"
  fi
  ensure_curl
  local newpass result
  newpass="$(generate_password)"
  local reset_js
  reset_js=$(cat <<'NODEJS'
const fs = require("fs");
const argon2 = require("argon2");
let input = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (chunk) => { input += chunk; });
process.stdin.on("end", async () => {
  try {
    const file = "/app/ztncui/src/etc/passwd";
    const users = JSON.parse(fs.readFileSync(file, "utf8"));
    if (!users.admin || typeof users.admin !== "object") {
      throw new Error("admin account not found");
    }
    users.admin.hash = await argon2.hash(input);
    users.admin.pass_set = true;
    users.admin.must_change_password = true;
    const tmp = file + ".reset-" + process.pid;
    fs.writeFileSync(tmp, JSON.stringify(users), { mode: 0o600 });
    fs.chmodSync(tmp, 0o600);
    fs.renameSync(tmp, file);
    process.stdout.write("ok");
  } catch (err) {
    process.stderr.write(String(err) + "\n");
    process.exit(1);
  }
});
NODEJS
)
  if ! result="$(printf '%s' "$newpass" | docker exec -i -w /app/ztncui/src "$CONTAINER_NAME" node -e "$reset_js" 2>&1)"; then
    die "重置密码失败：$result"
  fi
  [ "$result" = "ok" ] || die "重置密码失败：$result"

  mgr_log "已生成新的管理员随机密码："
  printf '\n    %s\n\n' "$newpass"
  if ! docker restart "$CONTAINER_NAME" >/dev/null 2>&1; then
    die "密码已更新，但容器重启失败，请手动执行 docker restart $CONTAINER_NAME"
  fi
  if ! wait_for_panel; then
    die "密码已更新，但面板未在 90 秒内恢复，请检查 docker logs $CONTAINER_NAME"
  fi
  mgr_log "旧密码已立即失效，所有已登录会话已退出。"
  mgr_log "请使用新密码登录，首次登录后仍会强制要求修改密码。"
}

do_uninstall() {
  local container_exists=0
  local image_name=""
  if command -v docker >/dev/null 2>&1 && docker container inspect "$CONTAINER_NAME" >/dev/null 2>&1; then
    container_exists=1
    image_name="$(docker inspect -f '{{.Config.Image}}' "$CONTAINER_NAME" 2>/dev/null || true)"
  fi
  if [ -z "$image_name" ]; then
    image_name="${IMAGE_NAME:-ztzt:${VERSION}}"
  fi

  if [ "$PURGE" -eq 1 ]; then
    mgr_log "即将彻底卸载 ZTZT："
    printf '  删除容器：%s\n  删除镜像：%s\n  删除数据目录：%s\n  删除管理命令：%s\n\n' \
      "$CONTAINER_NAME" "$image_name" "$DATA_DIR" "$MANAGER_PATH"
  else
    mgr_log "即将卸载 ZTZT："
    printf '  删除容器：%s\n  删除镜像：%s\n  保留数据目录：%s\n  保留管理命令：%s\n\n' \
      "$CONTAINER_NAME" "$image_name" "$DATA_DIR" "$MANAGER_PATH"
  fi

  local answer
  if [ "$ASSUME_YES" -ne 1 ]; then
    read -r -p "继续？输入 yes 确认: " answer || true
    [ "${answer:-}" = "yes" ] || { mgr_log "已取消。"; exit 0; }
  fi
  if [ "$PURGE" -eq 1 ] && [ "$ASSUME_YES" -ne 1 ]; then
    read -r -p "将永久删除数据目录和管理命令。输入 PURGE 确认: " answer || true
    [ "${answer:-}" = "PURGE" ] || { mgr_log "已取消。"; exit 0; }
  fi

  if [ "$container_exists" -eq 1 ]; then
    docker rm -f "$CONTAINER_NAME" >/dev/null || die "删除容器失败"
    mgr_log "容器 $CONTAINER_NAME 已删除。"
  else
    mgr_log "容器 $CONTAINER_NAME 不存在。"
  fi

  if [ -n "$image_name" ] && command -v docker >/dev/null 2>&1; then
    if docker image inspect "$image_name" >/dev/null 2>&1; then
      if docker rmi "$image_name" >/dev/null 2>&1; then
        mgr_log "镜像 $image_name 已删除。"
      else
        mgr_log "镜像 $image_name 未删除（可能正被其他容器使用）。"
      fi
    else
      mgr_log "未找到镜像 $image_name，已跳过。"
    fi
  fi

  if [ "$PURGE" -eq 1 ]; then
    case "$DATA_DIR" in
      ""|"/"|"/bin"|"/boot"|"/dev"|"/etc"|"/home"|"/lib"|"/lib64"|"/media"|"/mnt"|"/opt"|"/proc"|"/root"|"/run"|"/sbin"|"/srv"|"/sys"|"/tmp"|"/usr"|"/var")
        die "拒绝删除不安全的数据目录：$DATA_DIR" ;;
    esac
    rm -rf -- "$DATA_DIR" || die "删除数据目录失败"
    rm -rf -- "$CONFIG_DIR" || true
    rm -f -- "$MANAGER_PATH" || true
    mgr_log "已删除数据目录、管理命令和配置。"
    mgr_log "彻底卸载完成。"
  else
    mgr_log "数据目录已保留：$DATA_DIR"
    mgr_log "管理命令已保留：$MANAGER_PATH"
    mgr_log "重新安装：sudo ztzt install"
    mgr_log "如需彻底卸载并删除数据：sudo ztzt uninstall --purge"
  fi
}

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ] || [ "${1:-}" = "help" ]; then
  usage
  exit 0
fi
if [ "${1:-}" = "version" ] || [ "${1:-}" = "--version" ]; then
  version
  exit 0
fi

case "${1:-}" in
  install|upgrade|reset-password|uninstall) ACTION="$1"; shift ;;
  latest|last) ACTION="install"; LATEST=1; shift ;;
  "") ACTION="install" ;;
  -*) ACTION="install" ;;
  *) die "未知子命令：$1（使用 --help 查看用法）" ;;
esac

if [ "$ACTION" = "upgrade" ] && [ $# -gt 0 ] && [ "${1#-}" = "$1" ]; then
  case "$1" in
    latest|last) LATEST=1 ;;
    V*|[0-9]*) TARGET_VERSION="$1" ;;
    *) die "无效的版本号：$1" ;;
  esac
  shift
fi

while [ $# -gt 0 ]; do
  case "$1" in
    --last|--latest) LATEST=1; shift ;;
    --upgrade) UPGRADE=1; shift ;;
    --purge) PURGE=1; shift ;;
    --yes|-y) ASSUME_YES=1; shift ;;
    --no-pull) NO_PULL=1; EXTRA_ARGS+=(--no-pull); shift ;;
    --no-mirror) NO_MIRROR=1; EXTRA_ARGS+=(--no-mirror); shift ;;
    --image)
      [ $# -ge 2 ] || die "--image 需要一个值"
      IMAGE="$2"; EXTRA_ARGS+=(--image "$2"); shift 2 ;;
    --image-tar)
      [ $# -ge 2 ] || die "--image-tar 需要一个值"
      IMAGE_TAR="$2"; EXTRA_ARGS+=(--image-tar "$2"); shift 2 ;;
    --image-tar-url)
      [ $# -ge 2 ] || die "--image-tar-url 需要一个值"
      IMAGE_TAR_URL="$2"; EXTRA_ARGS+=(--image-tar-url "$2"); shift 2 ;;
    --tar-sha256)
      [ $# -ge 2 ] || die "--tar-sha256 需要一个值"
      IMAGE_TAR_SHA256="$2"; EXTRA_ARGS+=(--tar-sha256 "$2"); shift 2 ;;
    --data-dir)
      [ $# -ge 2 ] || die "--data-dir 需要一个值"
      DATA_DIR="$2"; shift 2 ;;
    --container-name)
      [ $# -ge 2 ] || die "--container-name 需要一个值"
      CONTAINER_NAME="$2"; shift 2 ;;
    --http-port)
      [ $# -ge 2 ] || die "--http-port 需要一个值"
      HTTP_PORT="$2"; shift 2 ;;
    --zt-port)
      [ $# -ge 2 ] || die "--zt-port 需要一个值"
      ZT_PORT="$2"; shift 2 ;;
    latest|last) LATEST=1; shift ;;
    -h|--help) usage; exit 0 ;;
    --version) version; exit 0 ;;
    *) die "未知参数：$1（使用 --help 查看用法）" ;;
  esac
done

if [ "$(id -u)" -ne 0 ]; then
  die "请使用 root 运行：sudo ztzt ..."
fi

case "$(uname -m)" in
  x86_64|amd64) ;;
  *) die "当前镜像仅支持 linux/amd64（x86_64），本机架构为 $(uname -m)" ;;
esac

if [ "$ACTION" != "uninstall" ] && { [ "$PURGE" -eq 1 ] || [ "$ASSUME_YES" -eq 1 ]; }; then
  die "--purge 和 --yes 只能与 uninstall 一起使用"
fi
if [ "$ACTION" != "install" ] && [ "$ACTION" != "upgrade" ] && [ "$LATEST" -eq 1 ]; then
  die "--last/--latest 只能用于 install 或 upgrade"
fi
if [ "$UPGRADE" -eq 1 ] && [ "$ACTION" != "install" ] && [ "$ACTION" != "upgrade" ]; then
  die "--upgrade 只能用于 install 或 upgrade"
fi

case "$ACTION" in
  upgrade)
    ensure_curl
    if [ -n "$TARGET_VERSION" ]; then
      target="$TARGET_VERSION"
    else
      target="latest"
    fi
    upgrade_args=(--upgrade --data-dir "$DATA_DIR" --container-name "$CONTAINER_NAME" --http-port "$HTTP_PORT" --zt-port "$ZT_PORT")
    if [ "${#EXTRA_ARGS[@]}" -gt 0 ]; then
      upgrade_args+=("${EXTRA_ARGS[@]}")
    fi
    run_external_installer "$target" "${upgrade_args[@]}"
    ;;
  reset-password)
    validate_port "--http-port" "$HTTP_PORT"
    do_reset_password
    ;;
  uninstall)
    do_uninstall
    ;;
  install)
    if [ "$LATEST" -eq 1 ]; then
      ensure_curl
      install_args=(--data-dir "$DATA_DIR" --container-name "$CONTAINER_NAME" --http-port "$HTTP_PORT" --zt-port "$ZT_PORT")
      if [ "$UPGRADE" -eq 1 ]; then
        install_args+=(--upgrade)
      fi
      if [ "${#EXTRA_ARGS[@]}" -gt 0 ]; then
        install_args+=("${EXTRA_ARGS[@]}")
      fi
      run_external_installer "latest" "${install_args[@]}"
    else
      do_install
    fi
    ;;
esac
