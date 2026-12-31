#!/usr/bin/env bash
# 模块 03：常用 Linux 软件与 GitHub CLI (gh) 安装

run_module() {
  need_root
  detect_os
  detect_region

  # RHEL/CentOS/Rocky/Alma 先尝试启用 EPEL 以补齐 htop/ncdu/jq/ripgrep 等包
  if [[ "$OS_FAMILY" == "rhel" ]]; then
    if ! rpm -q epel-release >/dev/null 2>&1; then
      log_info "正在安装 EPEL 扩展源..."
      pkg_install epel-release || log_warn "EPEL 安装失败，部分扩展工具可能无法直接安装。"
    fi
  fi

  log_info "正在刷新软件索引..."
  pkg_update || true

  local core_pkgs=() opt_pkgs=()
  if [[ "$OS_FAMILY" == "debian" ]]; then
    core_pkgs=(
      git curl wget jq vim tmux htop unzip zip tar gzip bzip2 xz-utils
      rsync tree lsof ncdu sysstat ca-certificates python3 bc
      net-tools iproute2 dnsutils tcpdump mtr-tiny
    )
    opt_pkgs=(ripgrep fd-find bat fzf btop)
  else
    core_pkgs=(
      git curl wget jq vim tmux htop unzip zip tar gzip bzip2 xz
      rsync tree lsof ncdu sysstat ca-certificates python3 bc
      net-tools iproute bind-utils tcpdump mtr
    )
    opt_pkgs=(ripgrep fd-find bat fzf btop)
  fi

  log_info "安装基础常用工具..."
  local p
  # 优先批量安装，失败再逐个兜底，避免单个包缺失拖垮全部
  if ! pkg_install "${core_pkgs[@]}" 2>/dev/null; then
    for p in "${core_pkgs[@]}"; do
      pkg_install "$p" || log_warn "跳过不可用软件包: $p"
    done
  fi

  log_info "安装推荐增强 CLI 工具（可选，失败自动跳过）..."
  for p in "${opt_pkgs[@]}"; do
    pkg_install "$p" 2>/dev/null || true
  done

  # Git 默认友好配置（避免中文文件名被转义）
  if has_cmd git; then
    git config --global core.quotepath false 2>/dev/null || true
    [[ -z "$(git config --global init.defaultBranch 2>/dev/null || true)" ]] && \
      git config --global init.defaultBranch main 2>/dev/null || true
    log_ok "已安装 git: $(git --version)"
  fi

  # 安装 GitHub CLI (gh)
  _install_gh_cli
}

_install_gh_cli() {
  if has_cmd gh; then
    log_ok "GitHub CLI (gh) 已存在: $(gh --version | head -n1)"
    return 0
  fi

  log_info "正在安装 GitHub CLI (gh)..."
  local gh_arch=""
  case "$OS_ARCH" in
    x86_64)  gh_arch="amd64" ;;
    aarch64) gh_arch="arm64" ;;
    armv7l)  gh_arch="armv6" ;;
    *)       log_warn "未知架构 ${OS_ARCH}，跳过 gh 安装。"; return 0 ;;
  esac

  # 获取最新版本号（走 gh_fetch / GitHub API，失败回退稳定版本）
  local ver=""
  ver="$(gh_fetch 'https://api.github.com/repos/cli/cli/releases/latest' '' auto 2>/dev/null \
    | grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"v[0-9.]+"' | head -n1 \
    | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' || true)"
  if [[ -z "$ver" ]]; then
    ver="2.63.2"
    log_warn "无法实时获取 gh 最新版本，使用回退版本 v${ver}"
  fi

  local tmpdir tarball url
  tmpdir="$(mktemp -d)"
  tarball="gh_${ver}_linux_${gh_arch}.tar.gz"
  url="https://github.com/cli/cli/releases/download/v${ver}/${tarball}"

  if gh_fetch "$url" "${tmpdir}/${tarball}" auto; then
    tar -xzf "${tmpdir}/${tarball}" -C "$tmpdir"
    $SUDO install -m 755 "${tmpdir}/gh_${ver}_linux_${gh_arch}/bin/gh" /usr/local/bin/gh
    rm -rf "$tmpdir"
    log_ok "已安装 gh: $(gh --version | head -n1)"
  else
    rm -rf "$tmpdir"
    log_warn "GitHub Release 下载失败，尝试通过包管理器安装 gh..."
    pkg_install gh || log_warn "gh 安装未完成，可稍后使用 gh_fetch.sh 手动下载。"
  fi
}
