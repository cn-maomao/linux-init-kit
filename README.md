# Linux 一键初始化工具箱（linux-init-kit）

模块化、轻量、兼容 **Debian / Ubuntu** 与 **CentOS / Rocky / AlmaLinux / Fedora** 两大主流 Linux 系列的服务器初始化脚本套件，自带全新编写的纯 Python 3 中文终端资源管理器 **`zhmon`**（参考 `htop`）。

## 目录结构

```text
linux-init-kit/
├── init.sh                  # 单文件远端引导脚本（支持本地直跑与 curl | bash 按地区拉取模块）
├── lib/
│   └── common.sh            # 公共库：系统探测、IP 地区判断、测速、GitHub 加速与直链规范化
├── modules/
│   ├── 01_mirror.sh         # 国内镜像站测速切换（海外 IP 自动跳过，失败自动回滚）
│   ├── 02_zram.sh           # ZRAM 内存压缩自动配置（zstd/lz4 优选 + systemd + sysctl）
│   ├── 03_packages.sh       # 常用软件安装（git / gh / jq / tmux / vim / ncdu / ripgrep 等）
│   ├── 04_nodejs.sh         # Node.js LTS 安装（二进制直装，支持国内 npmmirror 镜像）
│   ├── 05_extras.sh         # 实用增强（时区/NTP、BBR、journald 限额、nofile、SSH保活、Docker可选）
│   └── 06_zhmon.sh          # 部署中文资源管理器 zhmon 与全局命令 ghfetch
└── tools/
    ├── zhmon.py             # 中文终端资源管理器（纯 stdlib + curses，零第三方依赖）
    └── gh_fetch.sh          # GitHub 仓库文件直链快速读取/下载工具
```

## 快速开始

### 远端一键引导（无需先克隆仓库）

`init.sh` 已支持单文件远端引导：自动识别服务器 IP 区域，国内优先走 GitHub 镜像池（`ghfast.top` / `v4.gh-proxy.org` / `gh-proxy.com` / `ghproxy.net` / `mirror.ghproxy.com`）并自动回退直连，海外优先直连并自动回退镜像，按需拉取所选模块到临时目录并在退出时自动清理。

```bash
# 海外服务器直连引导
curl -fsSL https://raw.githubusercontent.com/cn-maomao/linux-init-kit/main/init.sh | bash

# 国内服务器通过镜像引导（可附加参数，如仅装 ZRAM + Node.js + zhmon）
curl -fsSL https://ghfast.top/https://raw.githubusercontent.com/cn-maomao/linux-init-kit/main/init.sh | bash -s -- --only 2,4,6 -y

# 指定分支或自定义仓库（Fork）
curl -fsSL https://raw.githubusercontent.com/你的用户名/linux-init-kit/main/init.sh | \
  LIK_REPO=你的用户名/linux-init-kit LIK_REF=main bash -s -- --all -y
```

### 本地克隆运行

```bash
# 1) 交互式运行（开始前可自由勾选模块）
bash /www/linux-init-kit/init.sh

# 2) 非交互全部执行
bash /www/linux-init-kit/init.sh --all -y

# 3) 仅执行指定模块（例如 ZRAM + Node.js + zhmon）
bash /www/linux-init-kit/init.sh --only 2,4,6 -y

# 4) 强制指定国内 / 海外策略
bash /www/linux-init-kit/init.sh --cn --all -y
bash /www/linux-init-kit/init.sh --global --skip-mirror -y

# 5) 顺便安装 Docker + 国内加速镜像
bash /www/linux-init-kit/init.sh --all --docker -y
```

## GitHub 文件直链快速读取

`init.sh --gh` 或安装后的全局命令 `ghfetch` 会自动识别服务器 IP 区域：海外服务器直连，国内服务器自动测速并选择最快可用的 GitHub 镜像前缀（`ghfast.top` / `v4.gh-proxy.org` / `gh-proxy.com` / `ghproxy.net` / `mirror.ghproxy.com`），支持 `blob` URL 自动转 `raw` 直链以及 `owner/repo@branch:path` 简写。

```bash
# 读取文件内容到终端
bash tools/gh_fetch.sh https://github.com/torvalds/linux/blob/master/README

# 使用简写下载到文件
ghfetch owner/repo@main:install.sh -o /tmp/install.sh

# 仅输出推荐的加速直链
ghfetch -u owner/repo:README.md

# 强制走代理 (-p) 或强制直连 (-d)
ghfetch -p https://raw.githubusercontent.com/user/repo/main/app.yml
ghfetch -d https://raw.githubusercontent.com/user/repo/main/app.yml
```

## 中文资源管理器 `zhmon`

- 启动：`zhmon`（支持 `-d 1.0` 调整刷新频率）
- 非交互快照：`zhmon --once -n 15`
- 特性：
  - 全中文界面与 CJK 双宽字符精准对齐
  - 多核 CPU 彩色条（用户/内核/IO等待）
  - 内存/缓冲/缓存彩色条，**自动识别 ZRAM 设备并显示压缩算法与压缩比**
  - 根分区磁盘与实时网络吞吐速率
  - 树状进程视图（`F5` / `T`）、关键字过滤（`/` 或 `F3`）、多字段排序（`F6` / `s` / `C` / `M` / `P`）
  - 进程详情弹窗（`Enter` / `i`）、发送信号（`F9` / `k`）、隐藏内核线程（`H`）、帮助面板（`F1` / `h`）
