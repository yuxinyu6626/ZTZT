#!/usr/bin/env bash
#
# One-click installer for the ZTZT (modern ztncui ZeroTier controller) image.
#
# Online install (after the image is available in a registry):
#   sudo bash install-ztzt.sh --image REGISTRY/REPO:TAG
#
# Offline install from a docker save tar:
#   sudo bash install-ztzt.sh --image-tar ZTZT-V1.0.0.0.tar.gz
#
# Install from a GitHub Release or any URL:
#   sudo bash install-ztzt.sh --image-tar-url URL --tar-sha256 HEX
#
# Existing installations are updated without touching persistent data:
#   sudo bash install-ztzt.sh --image REGISTRY/REPO:TAG --upgrade
#
set -Eeuo pipefail

IMAGE="${ZTNCUI_IMAGE:-}"
IMAGE_TAR="${ZTNCUI_IMAGE_TAR:-}"
IMAGE_TAR_URL="${ZTNCUI_IMAGE_TAR_URL:-}"
IMAGE_TAR_SHA256="${ZTNCUI_IMAGE_TAR_SHA256:-}"
DATA_DIR="${ZTNCUI_DATA_DIR:-/opt/ztzt}"
CONTAINER_NAME="${ZTNCUI_CONTAINER_NAME:-ztzt}"
HTTP_PORT="${ZTNCUI_HTTP_PORT:-3443}"
ZT_PORT="${ZTNCUI_ZT_PORT:-9994}"
TZ_NAME="${ZTNCUI_TZ:-Asia/Shanghai}"
UPGRADE=0
NO_PULL=0
TEMP_TAR=""

cleanup() {
  if [ -n "$TEMP_TAR" ]; then
    rm -f -- "$TEMP_TAR"
  fi
}
trap cleanup EXIT

log() { printf '[ztzt-install] %s\n' "$*"; }
warn() { printf '[ztzt-install] WARNING: %s\n' "$*" >&2; }
die() { printf '[ztzt-install] ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
用法：
  sudo bash install-ztzt.sh --image 仓库地址/镜像名:标签 [选项]
  sudo bash install-ztzt.sh --image-tar /path/to/ZTZT-V1.0.0.0.tar.gz [选项]
  sudo bash install-ztzt.sh --image-tar-url URL [--tar-sha256 HEX] [选项]

镜像相关：
  --image REPO:TAG       从镜像仓库拉取，或与 --image-tar 配合指定要运行的镜像
  --image-tar PATH       从 docker save 生成的 tar/tar.gz 离线安装
  --image-tar-url URL    从 Release/下载地址获取镜像 tar
  --tar-sha256 HEX       校验镜像 tar 的 SHA-256（用于 --image-tar 或 --image-tar-url）
  --no-pull              使用本机已有镜像，不执行 docker pull（--image 可用时）

部署选项：
  --data-dir PATH        数据目录，默认 /opt/ztzt
                         实际挂载 one/、etc/、config/ 三个子目录
  --container-name NAME  容器名，默认 ztzt
  --http-port PORT       面板 HTTP 端口，默认 3443
  --zt-port PORT         ZeroTier UDP/TCP 端口，默认 9994
  --upgrade              容器已存在时，先删除旧容器再按保留数据的方式重建
  -h, --help             显示本帮助

示例：
  sudo bash install-ztzt.sh --image-tar ./ZTZT-V1.0.0.0.tar.gz
  sudo bash install-ztzt.sh --image ztzt:V1.0.0.0 --no-pull
  sudo bash install-ztzt.sh --image-tar-url https://github.com/<OWNER>/ZTZT/releases/download/V1.0.0.0/ZTZT-V1.0.0.0.tar.gz --tar-sha256 <sha256>
  sudo bash install-ztzt.sh --image registry.example.com/namespace/ztzt:V1.0.0.0 --upgrade
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --image)
      [ $# -ge 2 ] || die "--image 需要一个值"
      IMAGE="$2"; shift 2 ;;
    --image-tar)
      [ $# -ge 2 ] || die "--image-tar 需要一个值"
      IMAGE_TAR="$2"; shift 2 ;;
    --image-tar-url)
      [ $# -ge 2 ] || die "--image-tar-url 需要一个值"
      IMAGE_TAR_URL="$2"; shift 2 ;;
    --tar-sha256)
      [ $# -ge 2 ] || die "--tar-sha256 需要一个值"
      IMAGE_TAR_SHA256="$2"; shift 2 ;;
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
    --upgrade) UPGRADE=1; shift ;;
    --no-pull) NO_PULL=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "未知参数：$1（使用 --help 查看用法）" ;;
  esac
done

[ -n "$IMAGE" ] || [ -n "$IMAGE_TAR" ] || [ -n "$IMAGE_TAR_URL" ] || {
  usage >&2
  die "必须提供 --image、--image-tar 或 --image-tar-url"
}

[ "$(id -u)" -eq 0 ] || die "请使用 root 运行：sudo bash $0 ..."

case "$(uname -m)" in
  x86_64|amd64) ;;
  *) die "当前镜像仅支持 linux/amd64（x86_64），本机架构为 $(uname -m)" ;;
esac

validate_port() {
  local name="$1" value="$2"
  case "$value" in
    ''|*[!0-9]*) die "$name 必须是数字端口：$value" ;;
  esac
  [ "$value" -ge 1 ] && [ "$value" -le 65535 ] || die "$name 超出端口范围：$value"
}
validate_port "--http-port" "$HTTP_PORT"
validate_port "--zt-port" "$ZT_PORT"
[ "$HTTP_PORT" != "$ZT_PORT" ] || die "--http-port 和 --zt-port 不能使用同一个端口"

if [ -n "$IMAGE_TAR" ]; then
  [ -f "$IMAGE_TAR" ] || die "找不到镜像 tar 文件：$IMAGE_TAR"
fi
if [ -n "$IMAGE_TAR" ] && [ -n "$IMAGE_TAR_URL" ]; then
  die "不能同时提供 --image-tar 和 --image-tar-url"
fi

if [ "$(uname -s)" != "Linux" ]; then
  die "只支持 Linux 服务器"
fi

ensure_curl() {
  command -v curl >/dev/null 2>&1 && return 0
  log "未找到 curl，安装 curl..."
  if command -v apt-get >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -y
    apt-get install -y --no-install-recommends ca-certificates curl
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y curl ca-certificates
  elif command -v yum >/dev/null 2>&1; then
    yum install -y curl ca-certificates
  else
    die "需要 curl 来检查服务是否就绪，且未找到支持的包管理器"
  fi
  command -v curl >/dev/null 2>&1 || die "curl 安装失败"
}

install_docker() {
  if command -v docker >/dev/null 2>&1; then
    return 0
  fi
  log "未找到 Docker，开始安装..."
  if command -v apt-get >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -y
    apt-get install -y --no-install-recommends ca-certificates curl docker.io
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y docker curl ca-certificates
  elif command -v yum >/dev/null 2>&1; then
    yum install -y docker curl ca-certificates
  else
    die "未找到支持的包管理器（apt-get/dnf/yum），请先手动安装 Docker"
  fi
  command -v docker >/dev/null 2>&1 || die "Docker 安装失败"

  if command -v systemctl >/dev/null 2>&1; then
    systemctl enable --now docker >/dev/null 2>&1 || systemctl start docker || true
  else
    service docker start >/dev/null 2>&1 || true
  fi
  local i
  for i in $(seq 1 20); do
    docker info >/dev/null 2>&1 && return 0
    sleep 1
  done
  die "Docker 已安装但守护进程未启动，请检查 systemctl status docker"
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

ensure_curl

if [ -n "$IMAGE_TAR_URL" ]; then
  TEMP_TAR="$(mktemp "${TMPDIR:-/tmp}/ztncui-image.XXXXXX.tar.gz")"
  log "下载镜像 tar：$IMAGE_TAR_URL"
  curl -fsSL --retry 3 --connect-timeout 15 --max-time 600 "$IMAGE_TAR_URL" -o "$TEMP_TAR" || \
    die "镜像 tar 下载失败"
  [ -s "$TEMP_TAR" ] || die "下载的镜像 tar 为空"
  IMAGE_TAR="$TEMP_TAR"
fi

if [ -n "$IMAGE_TAR_SHA256" ]; then
  [ -n "$IMAGE_TAR" ] || die "--tar-sha256 需要同时提供 --image-tar 或 --image-tar-url"
  EXPECTED_SHA256="$(printf '%s' "$IMAGE_TAR_SHA256" | tr 'A-F' 'a-f')"
  case "$EXPECTED_SHA256" in
    *[!0-9a-f]*|'') die "--tar-sha256 必须是 64 位十六进制 SHA-256" ;;
  esac
  [ "${#EXPECTED_SHA256}" -eq 64 ] || die "--tar-sha256 必须是 64 位十六进制 SHA-256"
  ACTUAL_SHA256="$(sha256sum "$IMAGE_TAR" | awk '{print $1}')"
  [ "$ACTUAL_SHA256" = "$EXPECTED_SHA256" ] || \
    die "镜像 tar SHA-256 校验失败：期望 $EXPECTED_SHA256，实际 $ACTUAL_SHA256"
  log "镜像 tar SHA-256 校验通过"
elif [ -n "$IMAGE_TAR_URL" ]; then
  warn "未提供 --tar-sha256，跳过下载文件完整性校验"
fi

install_docker
docker info >/dev/null 2>&1 || die "无法连接 Docker 守护进程"
check_tun

# Resolve the data directory to an absolute path before passing it to Docker.
mkdir -p "$DATA_DIR"
DATA_DIR="$(cd "$DATA_DIR" && pwd)"
[ -n "$DATA_DIR" ] || die "无法解析数据目录"

EXISTING_DATA=0
if [ -s "$DATA_DIR/etc/passwd" ]; then
  EXISTING_DATA=1
fi

mkdir -p "$DATA_DIR/one" "$DATA_DIR/etc" "$DATA_DIR/config"
chmod 700 "$DATA_DIR" "$DATA_DIR/one" "$DATA_DIR/etc" "$DATA_DIR/config"

CONTAINER_EXISTS=0
if docker container inspect "$CONTAINER_NAME" >/dev/null 2>&1; then
  CONTAINER_EXISTS=1
fi
if [ "$CONTAINER_EXISTS" -eq 1 ] && [ "$UPGRADE" -ne 1 ]; then
  die "容器 $CONTAINER_NAME 已存在。保留数据升级请加 --upgrade"
fi

# Acquire the image before stopping an existing container so a failed pull/load
# does not interrupt a running controller.
if [ -n "$IMAGE_TAR" ]; then
  log "加载离线镜像 tar：$IMAGE_TAR"
  LOAD_OUTPUT="$(docker load -i "$IMAGE_TAR" 2>&1)" || {
    printf '%s\n' "$LOAD_OUTPUT" >&2
    die "docker load 失败"
  }
  printf '%s\n' "$LOAD_OUTPUT"
  if [ -z "$IMAGE" ]; then
    IMAGE="$(printf '%s\n' "$LOAD_OUTPUT" | sed -n 's/^Loaded image: //p' | tail -n 1)"
  fi
  [ -n "$IMAGE" ] || die "无法从 tar 自动识别镜像名，请同时提供 --image"
elif [ "$NO_PULL" -eq 0 ]; then
  log "拉取镜像：$IMAGE"
  docker pull "$IMAGE" || die "镜像拉取失败。若为私有仓库，请先在该服务器执行 docker login 后重试"
fi

docker image inspect "$IMAGE" >/dev/null 2>&1 || die "找不到镜像：$IMAGE"
IMAGE_PLATFORM="$(docker image inspect "$IMAGE" --format '{{.Os}}/{{.Architecture}}')"
[ "$IMAGE_PLATFORM" = "linux/amd64" ] || die "镜像架构为 $IMAGE_PLATFORM，本脚本需要 linux/amd64"

if [ "$CONTAINER_EXISTS" -eq 0 ]; then
  if port_in_use tcp "$HTTP_PORT"; then die "TCP 端口 $HTTP_PORT 已被其他进程占用"; fi
  if port_in_use udp "$ZT_PORT"; then die "UDP 端口 $ZT_PORT 已被其他进程占用"; fi
  if port_in_use tcp "$ZT_PORT"; then die "TCP 端口 $ZT_PORT 已被其他进程占用"; fi
else
  log "检测到旧容器 $CONTAINER_NAME，删除后使用原数据目录重建（持久化数据不变）"
  docker rm -f "$CONTAINER_NAME" >/dev/null
fi

log "启动容器 $CONTAINER_NAME（HTTP $HTTP_PORT/TCP，ZeroTier $ZT_PORT/UDP+TCP）"
docker run -d \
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
  "$IMAGE" >/dev/null

BASE_URL="http://127.0.0.1:${HTTP_PORT}"
READY=0
for i in $(seq 1 90); do
  if curl -fsS --max-time 2 -o /dev/null "$BASE_URL/modern/" 2>/dev/null; then
    READY=1
    break
  fi
  if ! docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "$CONTAINER_NAME"; then
    break
  fi
  sleep 1
done

if [ "$READY" -ne 1 ]; then
  printf '\n%s\n' "===== 容器最近日志 =====" >&2
  docker logs --tail 120 "$CONTAINER_NAME" >&2 || true
  docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
  die "服务未在 90 秒内就绪，已移除启动失败的容器；数据目录 $DATA_DIR 未删除"
fi

PUBLIC_IP="$(curl -4 -fsS --max-time 5 https://api.ipify.org 2>/dev/null || true)"
if [ -z "$PUBLIC_IP" ]; then
  PUBLIC_IP="$(curl -4 -fsS --max-time 5 https://ipv4.icanhazip.com 2>/dev/null || true)"
fi
PUBLIC_IP="$(printf '%s' "$PUBLIC_IP" | tr -d '[:space:]')"
if [ -z "$PUBLIC_IP" ]; then
  PUBLIC_IP="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
fi

echo
echo "============================================================"
if [ "$EXISTING_DATA" -eq 1 ]; then
  log "保留已有数据启动完成。管理员密码保持原值，未重置。"
else
  log "全新安装完成。默认登录：admin / admin"
  log "首次登录会强制要求修改密码。"
fi
log "面板地址：http://${PUBLIC_IP:-<服务器IP>}:${HTTP_PORT}/modern/"
log "数据目录：$DATA_DIR"
log "容器名称：$CONTAINER_NAME"
log "镜像：$IMAGE"
echo "------------------------------------------------------------"
echo "防火墙/安全组需要放行："
echo "  TCP ${HTTP_PORT}  （面板）"
echo "  UDP ${ZT_PORT}   （ZeroTier 数据面）"
echo "不要对公网放行 TCP ${ZT_PORT}（ZeroTier 本机控制 API）。"
echo "面板目前使用 HTTP。生产或公网使用前请配置 HTTPS，或限制来源 IP。"
echo "============================================================"
