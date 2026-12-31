#!/usr/bin/env bash
# 模块 04：Node.js LTS 安装与 npm / pnpm / yarn 镜像配置

run_module() {
  need_root
  detect_os
  detect_region

  local target_major="${NODE_MAJOR:-22}"
  local need_install=1

  if has_cmd node; then
    local cur_ver cur_major
    cur_ver="$(node -v 2>/dev/null || echo 'v0.0.0')"
    cur_major="${cur_ver#v}"
    cur_major="${cur_major%%.*}"
    if [[ "$cur_major" =~ ^[0-9]+$ ]] && (( cur_major >= 18 )); then
      log_ok "检测到已安装 Node.js ${cur_ver}（>= 18），跳过二进制安装。"
      need_install=0
    else
      log_info "当前 Node.js ${cur_ver} 版本较旧，升级至 ${target_major}.x LTS..."
    fi
  fi

  if [[ "$need_install" -eq 1 ]]; then
    local dist_base="https://nodejs.org/dist"
    [[ "$IS_CN" -eq 1 ]] && dist_base="https://npmmirror.com/mirrors/node"

    log_info "从 ${dist_base} 获取 Node.js v${target_major}.x 最新版本信息..."
    local index_txt fname tmpdir
    index_txt="$(http_get_text "${dist_base}/latest-v${target_major}.x/SHASUMS256.txt" 8 || true)"
    if [[ -z "$index_txt" && "$IS_CN" -eq 1 ]]; then
      dist_base="https://nodejs.org/dist"
      index_txt="$(http_get_text "${dist_base}/latest-v${target_major}.x/SHASUMS256.txt" 8 || true)"
    fi

    fname="$(printf '%s\n' "$index_txt" | awk '{print $2}' | grep -E "^node-v${target_major}\.[0-9]+\.[0-9]+-linux-${ARCH_NODE}\.tar\.xz$" | head -n1 || true)"
    if [[ -z "$fname" ]]; then
      log_warn "未能在 SHASUMS256 中匹配到 linux-${ARCH_NODE} 包，尝试系统包管理器安装..."
      pkg_install nodejs npm || die "Node.js 安装失败。"
    else
      tmpdir="$(mktemp -d)"
      log_info "正在下载 ${fname}..."
      if ! http_download "${dist_base}/latest-v${target_major}.x/${fname}" "${tmpdir}/${fname}" 15; then
        rm -rf "$tmpdir"
        die "Node.js 下载失败: ${dist_base}/latest-v${target_major}.x/${fname}"
      fi
      # 校验 tar.xz 解压依赖
      has_cmd xz || pkg_install xz-utils || pkg_install xz || true
      $SUDO mkdir -p /usr/local/lib/nodejs
      $SUDO rm -rf /usr/local/lib/nodejs/current
      $SUDO tar -xJf "${tmpdir}/${fname}" -C /usr/local/lib/nodejs
      local extracted="${fname%.tar.xz}"
      $SUDO ln -sfn "/usr/local/lib/nodejs/${extracted}" /usr/local/lib/nodejs/current
      local bin
      for bin in node npm npx corepack; do
        if [[ -x "/usr/local/lib/nodejs/current/bin/${bin}" ]]; then
          $SUDO ln -sfn "/usr/local/lib/nodejs/current/bin/${bin}" "/usr/local/bin/${bin}"
        fi
      done
      rm -rf "$tmpdir"
      log_ok "已安装 Node.js: $(node -v)（路径: /usr/local/lib/nodejs/current）"
    fi
  fi

  # 配置国内 npm/pnpm/yarn 镜像
  if has_cmd npm; then
    if [[ "$IS_CN" -eq 1 ]]; then
      local registry="https://registry.npmmirror.com"
      npm config set registry "$registry" --global 2>/dev/null || npm config set registry "$registry"
      if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]]; then
        $SUDO -u "$SUDO_USER" npm config set registry "$registry" 2>/dev/null || true
      fi
      log_ok "已配置 npm 国内镜像: ${registry}"
    else
      log_info "当前为海外环境（${SERVER_COUNTRY}），保持 npm 官方源。"
    fi

    if ! has_cmd pnpm; then
      log_info "正在安装 pnpm..."
      $SUDO npm install -g pnpm --no-audit --no-fund >/dev/null 2>&1 || true
    fi
    if has_cmd pnpm; then
      [[ "$IS_CN" -eq 1 ]] && pnpm config set registry "https://registry.npmmirror.com" 2>/dev/null || true
      log_ok "pnpm 版本: $(pnpm -v)"
    fi
    if has_cmd yarn && [[ "$IS_CN" -eq 1 ]]; then
      yarn config set registry "https://registry.npmmirror.com" >/dev/null 2>&1 || true
    fi
  fi
}
