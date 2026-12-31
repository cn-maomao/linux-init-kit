#!/usr/bin/env bash
# 模块 01：国内镜像站自动测速与切换（海外 IP 自动跳过，失败自动回滚）

run_module() {
  need_root
  detect_os
  detect_region

  if [[ "$IS_CN" -eq 0 ]]; then
    log_ok "检测到当前服务器为非中国大陆 IP（${SERVER_COUNTRY}），跳过更换国内镜像源。"
    return 0
  fi

  log_info "检测到国内环境（${SERVER_COUNTRY}），开始对国内主流镜像站测速..."

  local candidates=(
    "清华大学TUNA|https://mirrors.tuna.tsinghua.edu.cn"
    "阿里云|https://mirrors.aliyun.com"
    "腾讯云|https://mirrors.cloud.tencent.com"
    "中科大USTC|https://mirrors.ustc.edu.cn"
    "华为云|https://mirrors.huaweicloud.com"
  )

  local best name url ms host
  best="$(pick_fastest_mirror "${candidates[@]}")" || true
  if [[ -z "$best" ]]; then
    log_warn "所有候选镜像站测速失败，保留系统原有软件源。"
    return 0
  fi
  name="${best%%|*}"
  url="$(printf '%s' "$best" | cut -d'|' -f2)"
  ms="${best##*|}"
  host="${url#https://}"
  host="${host#http://}"
  host="${host%%/*}"

  log_ok "最快镜像站：${name}（${ms} ms）-> ${host}"

  if [[ "$OS_FAMILY" == "debian" ]]; then
    _switch_debian_mirror "$host"
  elif [[ "$OS_FAMILY" == "rhel" ]]; then
    _switch_rhel_mirror "$host"
  fi
}

_switch_debian_mirror() {
  local host="$1"
  local repo_base="debian"
  local sec_base="debian-security"
  local changed=0
  local backups=()

  if [[ "$OS_ID" == "ubuntu" ]]; then
    if [[ "$OS_ARCH" == "x86_64" || "$OS_ARCH" == "i386" ]]; then
      repo_base="ubuntu"
    else
      repo_base="ubuntu-ports"
    fi
  fi

  # 1) deb822 格式（Ubuntu 24.04+ / Debian 12+）
  local deb822_files=(
    "/etc/apt/sources.list.d/ubuntu.sources"
    "/etc/apt/sources.list.d/debian.sources"
  )
  local f bak
  for f in "${deb822_files[@]}"; do
    [[ -f "$f" ]] || continue
    bak="${f}.bak.lik.$(date +%Y%m%d%H%M%S)"
    $SUDO cp -a "$f" "$bak"
    backups+=("$f|$bak")
    $SUDO sed -i -E \
      -e "s#https?://([a-z0-9.-]+)/(ubuntu|ubuntu-ports)/?#https://${host}/${repo_base}/#g" \
      -e "s#https?://(deb\.debian\.org|ftp\.[a-z.]+\.debian\.org|mirrors\.[a-z0-9.-]+)/debian/?#https://${host}/debian/#g" \
      -e "s#https?://(security\.debian\.org|mirrors\.[a-z0-9.-]+)/debian-security/?#https://${host}/${sec_base}/#g" \
      "$f"
    changed=1
    log_info "已更新 deb822 源: $f"
  done

  # 2) 传统 sources.list 格式
  if [[ -f /etc/apt/sources.list ]] && grep -qE '^deb ' /etc/apt/sources.list; then
    bak="/etc/apt/sources.list.bak.lik.$(date +%Y%m%d%H%M%S)"
    $SUDO cp -a /etc/apt/sources.list "$bak"
    backups+=("/etc/apt/sources.list|$bak")
    $SUDO sed -i -E \
      -e "s#https?://([a-z0-9.-]+)/(ubuntu|ubuntu-ports)/?#https://${host}/${repo_base}/#g" \
      -e "s#https?://(deb\.debian\.org|ftp\.[a-z.]+\.debian\.org|mirrors\.[a-z0-9.-]+)/debian/?#https://${host}/debian/#g" \
      -e "s#https?://(security\.debian\.org|mirrors\.[a-z0-9.-]+)/debian-security/?#https://${host}/${sec_base}/#g" \
      /etc/apt/sources.list
    changed=1
    log_info "已更新传统源: /etc/apt/sources.list"
  fi

  if [[ "$changed" -eq 0 ]]; then
    log_warn "未找到可更新的 APT 源文件，跳过。"
    return 0
  fi

  log_info "正在验证并刷新 APT 索引..."
  if ! pkg_update; then
    log_warn "使用 ${host} 刷新索引失败，正在自动回滚原配置..."
    local pair orig b
    for pair in "${backups[@]}"; do
      orig="${pair%%|*}"
      b="${pair#*|}"
      $SUDO cp -a "$b" "$orig"
    done
    pkg_update || true
    return 1
  fi
  log_ok "APT 镜像源切换并验证成功（${host}）"
}

_switch_rhel_mirror() {
  local host="$1"
  local backup_dir="/etc/yum.repos.d.bak.lik.$(date +%Y%m%d%H%M%S)"
  $SUDO cp -a /etc/yum.repos.d "$backup_dir"
  log_info "已备份 yum.repos.d -> $backup_dir"

  local changed=0 f
  case "$OS_ID" in
    centos)
      if [[ "$OS_VERSION_MAJOR" == "7" ]]; then
        for f in /etc/yum.repos.d/CentOS-*.repo; do
          [[ -f "$f" ]] || continue
          $SUDO sed -i -E \
            -e 's|^mirrorlist=|#mirrorlist=|g' \
            -e "s|^#?baseurl=https?://(mirror|vault)\.centos\.org/centos/\\$releasever|baseurl=https://${host}/centos-vault/7.9.2009|g" \
            -e "s|^#?baseurl=https?://(mirror|vault)\.centos\.org/centos/7|baseurl=https://${host}/centos-vault/7.9.2009|g" \
            "$f"
          changed=1
        done
      else
        for f in /etc/yum.repos.d/centos*.repo /etc/yum.repos.d/CentOS-*.repo; do
          [[ -f "$f" ]] || continue
          $SUDO sed -i -E \
            -e 's|^metalink=|#metalink=|g' \
            -e 's|^mirrorlist=|#mirrorlist=|g' \
            -e "s|^#?baseurl=https?://mirror\.stream\.centos\.org|baseurl=https://${host}/centos-stream|g" \
            -e "s|^#?baseurl=https?://mirror\.centos\.org/\\$contentdir|baseurl=https://${host}/centos-vault|g" \
            "$f"
          changed=1
        done
      fi
      ;;
    rocky)
      for f in /etc/yum.repos.d/[Rr]ocky*.repo; do
        [[ -f "$f" ]] || continue
        $SUDO sed -i -E \
          -e 's|^mirrorlist=|#mirrorlist=|g' \
          -e "s|^#?baseurl=https?://dl\.rockylinux\.org/\\$contentdir|baseurl=https://${host}/rocky|g" \
          "$f"
        changed=1
      done
      ;;
    almalinux)
      for f in /etc/yum.repos.d/almalinux*.repo; do
        [[ -f "$f" ]] || continue
        $SUDO sed -i -E \
          -e 's|^mirrorlist=|#mirrorlist=|g' \
          -e "s|^#?baseurl=https?://repo\.almalinux\.org/almalinux|baseurl=https://${host}/almalinux|g" \
          "$f"
        changed=1
      done
      ;;
    fedora)
      for f in /etc/yum.repos.d/fedora*.repo; do
        [[ -f "$f" ]] || continue
        $SUDO sed -i -E \
          -e 's|^metalink=|#metalink=|g' \
          -e "s|^#?baseurl=https?://download\.example/pub/fedora/linux|baseurl=https://${host}/fedora|g" \
          -e "s|^#?baseurl=https?://download\.fedoraproject\.org/pub/fedora/linux|baseurl=https://${host}/fedora|g" \
          "$f"
        changed=1
      done
      ;;
    *)
      log_warn "当前 RHEL 系发行版（${OS_ID}）暂无预设源模板，跳过自动替换（可保留原源）。"
      return 0
      ;;
  esac

  # 若存在 EPEL 也一并切换
  for f in /etc/yum.repos.d/epel*.repo; do
    [[ -f "$f" ]] || continue
    $SUDO sed -i -E \
      -e 's|^metalink=|#metalink=|g' \
      -e "s|^#?baseurl=https?://download\.(example|fedoraproject\.org)/pub/epel|baseurl=https://${host}/epel|g" \
      "$f"
    changed=1
  done

  if [[ "$changed" -eq 0 ]]; then
    log_warn "未匹配到可修改的 repo 文件，跳过。"
    return 0
  fi

  log_info "正在清理并重建 ${PKG_MGR} 缓存..."
  $SUDO "$PKG_MGR" clean all -q || true
  if ! pkg_update; then
    log_warn "使用 ${host} 刷新缓存失败，正在自动回滚 /etc/yum.repos.d..."
    $SUDO rm -rf /etc/yum.repos.d
    $SUDO mv "$backup_dir" /etc/yum.repos.d
    $SUDO "$PKG_MGR" clean all -q || true
    pkg_update || true
    return 1
  fi
  log_ok "${PKG_MGR} 镜像源切换并验证成功（${host}）"
}
