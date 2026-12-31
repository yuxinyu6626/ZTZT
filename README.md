# ZTZT

ZTZT 是一个基于 modern ztncui 的 ZeroTier 控制器 Docker 镜像，内置现代网页面板。

- 版本：`V1.0.0.0`
- 镜像：`ztzt:V1.0.0.0`（发布文件为 docker save tar）
- 平台：`linux/amd64`
- ZeroTier One：`1.16.2`
- ztncui：`0.8.14`

## 下载

在 [Releases](https://github.com/yuxinyu6626/ZTZT/releases) 下载：

- `ZTZT-V1.0.0.0.tar.gz`：Docker 镜像 tar
- `ZTZT-V1.0.0.0.tar.gz.sha256`：镜像 tar 的 SHA-256
- `install-ztzt.sh`：一键安装脚本

`ZTZT-V1.0.0.0.tar.gz` 的 SHA-256：

```text
f7883f2040343599b81dd217edbf46468a7d61cd6a326469b311da37f2d5f8b0
```

## 一键安装

要求：Linux x86_64、root 权限、主机支持 TUN/TAP。Docker 未安装时脚本会自动安装。

```bash
curl -fsSL https://github.com/yuxinyu6626/ZTZT/releases/download/V1.0.0.0/install-ztzt.sh \
  | sudo bash -s -- \
    --image-tar-url https://github.com/yuxinyu6626/ZTZT/releases/download/V1.0.0.0/ZTZT-V1.0.0.0.tar.gz \
    --tar-sha256 f7883f2040343599b81dd217edbf46468a7d61cd6a326469b311da37f2d5f8b0
```

也可以先下载脚本，再运行：

```bash
curl -fsSL https://github.com/yuxinyu6626/ZTZT/releases/download/V1.0.0.0/install-ztzt.sh -o /tmp/install-ztzt.sh
sudo bash /tmp/install-ztzt.sh \
  --image-tar-url https://github.com/yuxinyu6626/ZTZT/releases/download/V1.0.0.0/ZTZT-V1.0.0.0.tar.gz \
  --tar-sha256 f7883f2040343599b81dd217edbf46468a7d61cd6a326469b311da37f2d5f8b0
```

### 离线安装

如果镜像 tar 已在本机：

```bash
sudo bash install-ztzt.sh --image-tar /path/to/ZTZT-V1.0.0.0.tar.gz
```

### 保留数据升级

```bash
curl -fsSL https://github.com/yuxinyu6626/ZTZT/releases/download/V1.0.0.0/install-ztzt.sh -o /tmp/install-ztzt.sh
sudo bash /tmp/install-ztzt.sh \
  --image-tar-url https://github.com/yuxinyu6626/ZTZT/releases/download/V1.0.0.0/ZTZT-V1.0.0.0.tar.gz \
  --tar-sha256 f7883f2040343599b81dd217edbf46468a7d61cd6a326469b311da37f2d5f8b0 \
  --upgrade
```

### 默认配置

- 面板：`http://<服务器IP>:3443/modern/`
- 数据目录：`/opt/ztzt`
- 容器名：`ztzt`
- 面板端口：`3443/TCP`
- ZeroTier 端口：`9994/UDP`

首次安装后默认管理员为 `admin` / `admin`，首次登录会强制要求修改密码。已存在数据时升级不会重置密码。

## 安全提示

- 面板默认使用 HTTP，请在生产环境配置 HTTPS，或至少限制访问来源 IP。
- 防火墙/安全组只需放行面板 TCP 端口和 ZeroTier UDP 端口。
- **不要对公网放行 ZeroTier 的 TCP 端口**（本机控制 API）。
- 默认凭据仅用于首次安装和受控测试，请首次登录后立即修改为强密码。
- 请勿在公共聊天、截图或文档中记录你的管理员密码或服务器密钥。

## 版本

### V1.0.0.0

- 首个发布版本，基于 `modern43` 镜像重新打标签为 `ztzt:V1.0.0.0`。
- 首次安装使用 `admin` / `admin` 并强制首次登录改密。
- 不生成明文初始化密码文件，旧版本遗留文件会删除并排除出备份。
- 支持控制器备份/恢复，恢复前自动快照，失败自动回滚。
- 密码只要求非空、最长 160 位。
- 默认容器名 `ztzt`，默认数据目录 `/opt/ztzt`。
