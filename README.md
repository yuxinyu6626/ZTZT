# ZTZT

ZTZT 是一个基于 modern ztncui 的 ZeroTier 控制器 Docker 镜像，内置现代网页面板。

- 当前版本：`V1.0.0.2`
- 镜像：`ztzt:V1.0.0.2`
- 平台：`linux/amd64`
- ZeroTier One：`1.16.2`
- ztncui：`0.8.14`

## 一键安装最新版

要求：Linux x86_64、root 权限、主机支持 TUN/TAP。Docker 未安装时脚本会自动安装。

```bash
curl -fsSL https://github.com/yuxinyu6626/ZTZT/releases/latest/download/install-ztzt.sh | sudo bash
```

安装过程使用中文提示，并显示下载进度。全新安装会自动生成随机管理员密码，只在安装完成时显示一次；首次登录后必须修改密码。

下载镜像前，安装器会自动测试以下源的速度并选择最快的：

- GitHub 直连
- `gh-proxy.com`
- `ghproxy.net`
- `ghfast.top`

第三方镜像仅用于下载公开的安装脚本和镜像 tar。镜像 tar 下载后始终强制校验内置的 SHA-256，校验失败会自动换下一个源；安装脚本会优先使用 GitHub Release 提供的 `install-ztzt.sh.sha256` 进行校验。加 `--no-mirror` 可禁用第三方镜像，只使用 GitHub 直连。

镜像 tar 下载不再设置总时长限制；只保留连接超时和断流检测（连续 180 秒低于 1 KB/s 时切换源）。

通过管道执行安装脚本时，管理命令 `/usr/local/bin/ztzt` 的补装下载，以及 `ztzt upgrade` 获取新版安装脚本时，也会使用同样的自动测速和失败切换；不再只直连 GitHub。

## 指定版本安装

```bash
# 安装 V1.0.0.2
curl -fsSL https://github.com/yuxinyu6626/ZTZT/releases/download/V1.0.0.2/install-ztzt.sh | sudo bash
```

也可以使用 `--last`、`--latest` 或直接写 `last` 安装最新版：

```bash
curl -fsSL https://github.com/yuxinyu6626/ZTZT/releases/latest/download/install-ztzt.sh | sudo bash -s -- --last
```

## 默认配置

- 面板：`http://<服务器IP>:3443/modern/`
- 数据目录：`/opt/ztzt`
- 容器名：`ztzt`
- 面板端口：`3443/TCP`
- ZeroTier 端口：`9994/UDP`

服务器防火墙/云安全组需要放行 `TCP 3443` 和 `UDP 9994`。**不要对公网放行 TCP 9994**。

面板默认使用 HTTP，HTTPS 请自行通过 Nginx/Caddy 反向代理并配置证书。

## 管理命令

首次安装完成后会自动安装 `/usr/local/bin/ztzt`：

```bash
sudo ztzt install                 # 安装/重新安装
sudo ztzt install --last          # 安装最新版
sudo ztzt upgrade                 # 升级到最新版（保留数据）
sudo ztzt upgrade V1.0.0.2        # 升级/切换到指定版本
sudo ztzt upgrade --last          # 升级到最新版
sudo ztzt reset-password          # 重置 admin 密码为新的随机密码
sudo ztzt uninstall               # 卸载容器和当前镜像（保留数据和命令）
sudo ztzt uninstall --purge       # 卸载并删除数据、管理命令和配置
sudo ztzt version                 # 显示版本
```

- `reset-password`：生成新的随机密码并只显示一次，旧密码立即失效，所有已登录会话退出，首次登录后强制改密。
- `sudo ztzt uninstall` 和 `--purge` 都会删除当前容器及当前安装使用的 ZTZT 镜像；Docker 本身不会被卸载。
- 默认卸载保留 `/opt/ztzt` 数据目录和 `/usr/local/bin/ztzt` 管理命令。
- `uninstall --purge` 还会删除数据目录、管理命令和 `/etc/ztzt` 配置，需要额外输入 `PURGE` 确认。
- 如果管理命令因网络问题未能安装，可直接重新运行安装命令（脚本会自动补装）；也可在服务器上下载 `install-ztzt.sh` 后执行 `sudo install -m 755 install-ztzt.sh /usr/local/bin/ztzt`。
- 配置保存在 `/etc/ztzt/ztzt.conf`（仅 root 可读）。

## 离线安装

```bash
sudo bash install-ztzt.sh --image-tar /path/to/ZTZT-V1.0.0.2.tar.gz
```

从 URL 下载镜像 tar：

```bash
sudo bash install-ztzt.sh \
  --image-tar-url https://example.com/ZTZT-V1.0.0.2.tar.gz \
  --tar-sha256 <SHA256>
```

## 自定义端口

```bash
sudo bash install-ztzt.sh \
  --data-dir /tmp/ztzt-installer-test \
  --container-name ztzt-installer-test \
  --http-port 3447 \
  --zt-port 9996 \
  --image-tar /path/to/ZTZT-V1.0.0.2.tar.gz
```

## 安全提示

- 面板默认使用 HTTP，生产环境请配置 HTTPS 或限制访问来源 IP。
- 防火墙/安全组只放行面板 TCP 端口和 ZeroTier UDP 端口。
- 不要对公网放行 ZeroTier 的 TCP 端口（本机控制 API）。
- 初始密码随机生成，只显示一次；请首次登录后立即改为自己的强密码。
- 不要在公共聊天、截图或文档中记录管理员密码、SSH 密码或服务器密钥。

## 版本

### V1.0.0.2

- 新增主页“服务器性能”仪表盘：CPU 使用率、内存使用率、磁盘使用率、系统负载和运行时间，每 5 秒自动刷新。
- 性能数据通过管理员接口 `/modern/api/system/stats` 读取运行容器所在服务器。
- 移除主页右上角“查看网络列表”按钮。
- 移除网络详情页右上角“复制网络 ID”和“返回网络列表”两个按钮（网络 ID 旁的小复制图标保留）。
- 侧边栏底部显示面板版本号 `ZTZT V1.0.0.2`。
- 面板版本号显示在“最后更新”时间上方。
- 品牌名称和页面标题由 `ZEROTIER` 改为 `ZTZT`。
- 修复安装脚本清理逻辑，避免 `ztzt version`、`--help` 等只读命令误删管理员密码文件。
- 添加黄色闪电品牌 favicon（`favicon.ico`、`favicon.svg`）和 `apple-touch-icon.png`，浏览器标签页和书签会显示站点图标。
- 镜像 tar：`ZTZT-V1.0.0.2.tar.gz`。

### V1.0.0.1

- 全新安装改为随机初始密码，安装时显示一次，首次登录强制改密。
- 不生成明文初始化密码文件，旧版本遗留文件会删除并排除出备份。
- 安装器新增中文下载进度，隐藏 `apt-get` 默认输出，统一中文提示。
- 支持通过 `releases/latest` 安装最新版；支持 `--last` / `--latest`。
- 安装完成后自动提供 `ztzt` 管理命令，集成安装、升级、重置密码、卸载。
- 修复管道安装时管理命令下载失败的问题；管理脚本补装和 `ztzt upgrade` 均自动测速并切换下载源。
- 默认数据目录 `/opt/ztzt`，默认容器名 `ztzt`，支持一键函数 `sudo ztzt upgrade` 等常用操作。

### V1.0.0.0

- 初始发布版本：ZTZT 镜像、GitHub Releases 托管、备份/恢复、强制首次改密、默认容器名 `ztzt`。
