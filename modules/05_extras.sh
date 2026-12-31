#!/usr/bin/env bash
# 模块 05：实用增强（时区同步 / BBR 拥塞控制 / Journald 限额 / 文件句柄 / SSH 保活 / Docker 可选）

run_module() {
  need_root
  detect_os
  detect_region

  # 1) 时区与 NTP 同步（国内默认 Asia/Shanghai）
  if [[ "$IS_CN" -eq 1 || "${SET_TZ:-0}" -eq 1 ]]; then
    if has_cmd timedatectl; then
      $SUDO timedatectl set-timezone Asia/Shanghai 2>/dev/null || true
      $SUDO timedatectl set-ntp true 2>/dev/null || true
      log_ok "已设置时区为 Asia/Shanghai 并启用 NTP 时间同步。"
    elif [[ -f /usr/share/zoneinfo/Asia/Shanghai ]]; then
      $SUDO ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime
      log_ok "已设置时区为 Asia/Shanghai。"
    fi
  fi

  # 2) TCP BBR 拥塞控制（内核 >= 4.9）
  if [[ -r /proc/sys/net/ipv4/tcp_available_congestion_control ]]; then
    $SUDO modprobe tcp_bbr 2>/dev/null || true
    if grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control; then
      $SUDO tee /etc/sysctl.d/99-bbr.conf >/dev/null <<'EOF'
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
EOF
      $SUDO sysctl -p /etc/sysctl.d/99-bbr.conf >/dev/null 2>&1 || true
      log_ok "已启用 TCP BBR 拥塞控制。"
    else
      log_warn "当前内核不支持 BBR（跳过）。"
    fi
  fi

  # 3) systemd-journald 日志大小限制
  if [[ -d /etc/systemd ]]; then
    $SUDO mkdir -p /etc/systemd/journald.conf.d
    $SUDO tee /etc/systemd/journald.conf.d/99-limit.conf >/dev/null <<'EOF'
[Journal]
SystemMaxUse=200M
SystemKeepFree=500M
MaxRetentionSec=14day
EOF
    has_cmd systemctl && $SUDO systemctl restart systemd-journald 2>/dev/null || true
    log_ok "已限制 journald 日志上限为 200M / 14天。"
  fi

  # 4) 提升系统打开文件数上限
  if [[ -d /etc/security/limits.d ]]; then
    $SUDO tee /etc/security/limits.d/99-nofile.conf >/dev/null <<'EOF'
* soft nofile 65535
* hard nofile 65535
root soft nofile 65535
root hard nofile 65535
EOF
    log_ok "已配置 nofile 文件描述符上限为 65535。"
  fi

  # 5) SSH 保活（仅在 sshd -t 校验通过时重载）
  if [[ -d /etc/ssh/sshd_config.d ]] && has_cmd sshd; then
    local ssh_drop=/etc/ssh/sshd_config.d/99-keepalive.conf
    $SUDO tee "$ssh_drop" >/dev/null <<'EOF'
ClientAliveInterval 60
ClientAliveCountMax 3
EOF
    if $SUDO sshd -t 2>/dev/null; then
      has_cmd systemctl && $SUDO systemctl reload sshd 2>/dev/null || $SUDO systemctl reload ssh 2>/dev/null || true
      log_ok "已配置 SSH 会话保活（60s x 3）。"
    else
      $SUDO rm -f "$ssh_drop"
      log_warn "sshd 配置校验未通过，已回滚 SSH 保活配置。"
    fi
  fi

  # 6) 实用 Shell 别名
  $SUDO tee /etc/profile.d/linux-init-kit.sh >/dev/null <<'EOF'
# 由 linux-init-kit 注入的便捷别名
alias ll='ls -alF --color=auto'
alias la='ls -A --color=auto'
alias l='ls -CF --color=auto'
alias grep='grep --color=auto'
EOF
  log_ok "已写入便捷 Shell 别名: /etc/profile.d/linux-init-kit.sh"

  # 7) 可选安装 Docker + 国内镜像加速
  local want_docker="${INSTALL_DOCKER:-0}"
  if [[ "$want_docker" -eq 0 && "${AUTO_YES:-0}" -eq 0 && -t 0 ]]; then
    printf '是否顺便安装 Docker Engine 并配置镜像加速？[y/N]: '
    read -r _dk || _dk="n"
    [[ "$_dk" =~ ^[yY]$ ]] && want_docker=1
  fi
  if [[ "$want_docker" -eq 1 ]]; then
    _install_docker
  fi
}

_install_docker() {
  if has_cmd docker; then
    log_ok "Docker 已安装: $(docker --version)"
  else
    log_info "正在安装 Docker Engine..."
    local tmp
    tmp="$(mktemp)"
    if [[ "$IS_CN" -eq 1 ]]; then
      if http_download 'https://get.docker.com' "$tmp" 15; then
        $SUDO sh "$tmp" --mirror Aliyun || log_warn "Docker 官方脚本(Aliyun镜像)安装失败。"
      else
        log_warn "下载 get.docker.com 失败。"
      fi
    else
      if http_download 'https://get.docker.com' "$tmp" 15; then
        $SUDO sh "$tmp" || log_warn "Docker 安装失败。"
      fi
    fi
    rm -f "$tmp"
  fi

  if has_cmd docker && [[ "$IS_CN" -eq 1 ]]; then
    $SUDO mkdir -p /etc/docker
    if [[ ! -f /etc/docker/daemon.json ]]; then
      $SUDO tee /etc/docker/daemon.json >/dev/null <<'EOF'
{
  "registry-mirrors": [
    "https://docker.m.daocloud.io",
    "https://docker.1panel.live",
    "https://hub.rat.dev"
  ],
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "50m",
    "max-file": "3"
  }
}
EOF
      log_ok "已写入 /etc/docker/daemon.json（镜像加速 + 日志轮转）。"
    fi
    has_cmd systemctl && $SUDO systemctl enable --now docker 2>/dev/null || true
  fi
}
