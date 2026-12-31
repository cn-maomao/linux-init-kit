#!/usr/bin/env bash
# Linux 初始化单文件远端引导脚本（本地直跑 / curl|bash 自动按国内外镜像拉取模块）
set -euo pipefail

REPO="${LIK_REPO:-cn-maomao/linux-init-kit}"; REF="${LIK_REF:-main}"
RAW="https://raw.githubusercontent.com/${REPO}/${REF}"
MIRRORS=("https://ghfast.top/" "https://v4.gh-proxy.org/" "https://gh-proxy.com/" "https://ghproxy.net/" "https://mirror.ghproxy.com/")
MODS=(
  "01_mirror.sh|国内镜像站测速切换（海外IP自动跳过）"
  "02_zram.sh|ZRAM 内存压缩自动配置与调优"
  "03_packages.sh|常用软件安装（git/gh/jq/tmux/vim/curl等）"
  "04_nodejs.sh|Node.js LTS 安装与 npm/pnpm 镜像配置"
  "05_extras.sh|实用增强（BBR/时区/SSH保活/日志限额/Docker可选）"
  "06_zhmon.sh|安装中文界面资源管理器 zhmon（参考htop）"
)
SEL=(); for _ in "${MODS[@]}"; do SEL+=(1); done
AUTO_YES=0; FORCE_REGION=""; INSTALL_DOCKER="${INSTALL_DOCKER:-0}"; GH_MODE=0; GH_ARGS=()

usage() {
  printf '用法: bash init.sh [选项] | curl -fsSL %s/init.sh | bash -s -- [选项]\n' "$RAW"
  printf '  --all 全选  --only 1,2,6 指定模块  --skip-mirror 跳过换源  --docker 装Docker\n'
  printf '  --cn/--global 强制区域  -y/--yes 直接执行  --gh <url|repo> 读直链  -h 帮助\n'
  printf '环境: LIK_REPO=%s  LIK_REF=%s\n' "$REPO" "$REF"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --all)         for i in "${!SEL[@]}"; do SEL[$i]=1; done; shift ;;
    --only)        for i in "${!SEL[@]}"; do SEL[$i]=0; done; IFS=',' read -ra _a <<< "${2:?缺少序号}"
                   for x in "${_a[@]}"; do [[ "$x" =~ ^[1-9][0-9]*$ && $x -le ${#SEL[@]} ]] && SEL[$((x-1))]=1; done; shift 2 ;;
    --skip-mirror) SEL[0]=0; shift ;;
    --cn)          FORCE_REGION=cn; shift ;;
    --global)      FORCE_REGION=global; shift ;;
    --docker)      INSTALL_DOCKER=1; shift ;;
    -y|--yes)      AUTO_YES=1; shift ;;
    --gh)          shift; GH_MODE=1; GH_ARGS=("$@"); break ;;
    -h|--help)     usage; exit 0 ;;
    *)             echo "[错误] 未知参数: $1（-h 查看帮助）" >&2; exit 1 ;;
  esac
done

_self="${BASH_SOURCE[0]:-}"; _dir=""
[[ -n "$_self" && -f "$_self" ]] && _dir="$(cd "$(dirname "$_self")" && pwd)"
if [[ -n "$_dir" && -f "${_dir}/lib/common.sh" ]]; then
  BASE_DIR="$_dir"; REMOTE=0
else
  BASE_DIR="$(mktemp -d)"; trap 'rm -rf "$BASE_DIR"' EXIT; REMOTE=1
fi

_dl() {
  if command -v curl >/dev/null 2>&1; then curl -fsSL --connect-timeout 3 --max-time 15 "$1" -o "$2"
  elif command -v wget >/dev/null 2>&1; then wget -qT 15 -O "$2" "$1"
  else echo "[错误] 缺少 curl 或 wget" >&2; return 1; fi
}
_gt() {
  if command -v curl >/dev/null 2>&1; then curl -fsSL --connect-timeout 2 --max-time 3 "$1" 2>/dev/null
  elif command -v wget >/dev/null 2>&1; then wget -qO- -T 3 "$1" 2>/dev/null; fi
}
_IS_CN=""; _CC=""; _PROBED=0; _PFX=""; _PFX_OK=0
_probe_cn() {
  _PROBED=1; local u c
  case "$FORCE_REGION" in cn) _IS_CN=1; _CC="CN(手动指定)"; return 0 ;; global) _IS_CN=0; _CC="GLOBAL(手动指定)"; return 0 ;; esac
  for u in 'http://ip-api.com/line/?fields=countryCode' 'https://ifconfig.co/country-iso' 'https://ipinfo.io/country'; do
    c="$(_gt "$u" | tr -d '[:space:]' | tr '[:lower:]' '[:upper:]' || true)"
    [[ "$c" =~ ^[A-Z]{2}$ ]] && { _CC="$c"; [[ "$c" == "CN" ]] && _IS_CN=1 || _IS_CN=0; return 0; }
  done
  return 0
}
_fetch() {
  local rel="$1" dst="${BASE_DIR}/$1" p h cn urls=()
  [[ "$REMOTE" -eq 0 && -f "$dst" ]] && return 0
  mkdir -p "$(dirname "$dst")"; [[ "$_PROBED" -eq 0 ]] && _probe_cn; cn="${IS_CN:-${_IS_CN:-0}}"
  [[ "$_PFX_OK" -eq 1 ]] && urls+=("${_PFX}${RAW}/${rel}")
  if [[ "$cn" -eq 1 ]]; then
    for p in "${MIRRORS[@]}"; do [[ "$_PFX_OK" -eq 0 || "$p" != "$_PFX" ]] && urls+=("${p}${RAW}/${rel}"); done
    [[ "$_PFX_OK" -eq 0 || -n "$_PFX" ]] && urls+=("${RAW}/${rel}")
  else
    [[ "$_PFX_OK" -eq 0 || -n "$_PFX" ]] && urls+=("${RAW}/${rel}")
    for p in "${MIRRORS[@]}"; do [[ "$_PFX_OK" -eq 0 || "$p" != "$_PFX" ]] && urls+=("${p}${RAW}/${rel}"); done
  fi
  for p in "${urls[@]}"; do
    if _dl "$p" "$dst" && [[ -s "$dst" ]]; then
      h=""; IFS= read -r h < "$dst" || true
      case "${h,,}" in *'<!doctype'*|*'<html>'*|*'<html '*) continue ;; esac
      [[ "$_PFX_OK" -eq 0 ]] && { _PFX="${p%"${RAW}/${rel}"}"; _PFX_OK=1; }; return 0
    fi
  done
  rm -f "$dst"; echo "[错误] 无法拉取: $rel" >&2; return 1
}

export FORCE_REGION
if [[ "$GH_MODE" -eq 1 ]]; then
  _fetch lib/common.sh; _fetch tools/gh_fetch.sh
  bash "${BASE_DIR}/tools/gh_fetch.sh" ${GH_ARGS[@]+"${GH_ARGS[@]}"}; exit $?
fi

_fetch lib/common.sh; . "${BASE_DIR}/lib/common.sh"
[[ -n "$_IS_CN" && -n "$_CC" ]] && { IS_CN="$_IS_CN"; SERVER_COUNTRY="$_CC"; }
detect_os; ensure_net_tools; detect_region
printf '\n%b%b=== Linux 初始化工具箱 ===%b\n系统: %s %s (%s/%s)  区域: %s  来源: %s  GitHub: %s\n\n' \
  "$C_BOLD" "$C_CYAN" "$C_RST" "$OS_ID" "$OS_VERSION" "$OS_FAMILY" "$OS_ARCH" "$SERVER_COUNTRY" \
  "$([[ "$REMOTE" -eq 1 ]] && echo '远端拉取' || echo '本地')" "$([[ "$IS_CN" -eq 1 ]] && echo '镜像优先' || echo '直连优先')"

_tty=""
if [[ -t 1 ]]; then
  if [[ -t 0 ]]; then _tty=/dev/stdin; elif (: </dev/tty) 2>/dev/null; then _tty=/dev/tty; fi
fi
if [[ "$AUTO_YES" -eq 0 && -n "$_tty" ]]; then
  while true; do
    for i in "${!MODS[@]}"; do
      printf '  [%s] %d. %s\n' "$([[ "${SEL[$i]}" -eq 1 ]] && echo x || echo ' ')" "$((i+1))" "${MODS[$i]#*|}"
    done
    printf '\n输入序号切换(如 1 3 4)，a全选，n全不选，q退出，回车开始: '
    read -r _ans < "$_tty" || break
    case "$_ans" in
      "") break ;; q|Q) log_info "已取消。"; exit 0 ;;
      a|A) for i in "${!SEL[@]}"; do SEL[$i]=1; done ;; n|N) for i in "${!SEL[@]}"; do SEL[$i]=0; done ;;
      *) for _t in $_ans; do [[ "$_t" =~ ^[1-9][0-9]*$ && $_t -le ${#SEL[@]} ]] && SEL[$((_t-1))]=$((1 - SEL[$((_t-1))])); done ;;
    esac; echo
  done
fi

export BASE_DIR IS_CN SERVER_COUNTRY OS_ID OS_ID_LIKE OS_VERSION OS_VERSION_MAJOR OS_CODENAME OS_ARCH ARCH_DEB ARCH_NODE OS_FAMILY PKG_MGR INSTALL_DOCKER AUTO_YES GH_ACTIVE_PROXY GH_PROXY_CHECKED
for i in "${!MODS[@]}"; do
  [[ "${SEL[$i]}" -eq 1 ]] || continue
  _f="${MODS[$i]%%|*}"; log_step "[$((i+1))/${#MODS[@]}] ${MODS[$i]#*|}"
  _fetch "modules/${_f}"; [[ "$_f" == "06_zhmon.sh" ]] && _fetch tools/zhmon.py
  bash -c 'set -euo pipefail; . "$1"; . "$2"; run_module' _ "${BASE_DIR}/lib/common.sh" "${BASE_DIR}/modules/${_f}"
done
log_ok "全部已选任务执行完毕！运行 zhmon 可打开中文资源管理器。"
