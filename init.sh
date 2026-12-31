#!/usr/bin/env bash
# Linux 一键初始化精简主脚本（核心逻辑见 lib/ 与 modules/）
set -euo pipefail

BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck source=lib/common.sh
. "${BASE_DIR}/lib/common.sh"

MODULES=(
  "01_mirror.sh|国内镜像站测速切换（海外IP自动跳过）|1"
  "02_zram.sh|ZRAM 内存压缩自动配置与调优|1"
  "03_packages.sh|常用软件安装（git/gh/jq/tmux/vim/curl等）|1"
  "04_nodejs.sh|Node.js LTS 安装与 npm/pnpm 镜像配置|1"
  "05_extras.sh|实用增强（BBR/时区/SSH保活/日志限额/Docker可选）|1"
  "06_zhmon.sh|安装中文界面资源管理器 zhmon（参考htop）|1"
)

SEL=(); for m in "${MODULES[@]}"; do SEL+=("${m##*|}"); done
AUTO_YES=0; FORCE_REGION=""; INSTALL_DOCKER="${INSTALL_DOCKER:-0}"

usage() {
  echo "用法: bash init.sh [选项]"
  echo "  --all            选择全部模块    --only 1,2,6     仅运行指定序号"
  echo "  --skip-mirror    跳过换源        --cn / --global  强制指定国内/海外"
  echo "  --docker         附带安装Docker  -y, --yes        跳过确认直接执行"
  echo "  --gh <url|repo>  快速读取GitHub文件直链           -h, --help  帮助"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --all)         for i in "${!SEL[@]}"; do SEL[$i]=1; done; shift ;;
    --only)        for i in "${!SEL[@]}"; do SEL[$i]=0; done
                   IFS=',' read -ra _ids <<< "${2:?}"; for id in "${_ids[@]}"; do
                     [[ "$id" =~ ^[1-9][0-9]*$ && $id -le ${#SEL[@]} ]] && SEL[$((id-1))]=1
                   done; shift 2 ;;
    --skip-mirror) SEL[0]=0; shift ;;
    --cn)          FORCE_REGION=cn; shift ;;
    --global)      FORCE_REGION=global; shift ;;
    --docker)      INSTALL_DOCKER=1; shift ;;
    -y|--yes)      AUTO_YES=1; shift ;;
    --gh)          shift; exec bash "${BASE_DIR}/tools/gh_fetch.sh" "$@" ;;
    -h|--help)     usage; exit 0 ;;
    *)             die "未知参数: $1（-h 查看帮助）" ;;
  esac
done

detect_os; ensure_net_tools; detect_region

printf '\n%b%b=== Linux 初始化工具箱 ===%b\n' "$C_BOLD" "$C_CYAN" "$C_RST"
printf '系统: %s %s (%s/%s)  IP区域: %s  GitHub模式: %s\n\n' \
  "$OS_ID" "$OS_VERSION" "$OS_FAMILY" "$OS_ARCH" "$SERVER_COUNTRY" "$([[ "$IS_CN" -eq 1 ]] && echo '镜像优先' || echo '直连优先')"

if [[ "$AUTO_YES" -eq 0 && -t 0 ]]; then
  while true; do
    for i in "${!MODULES[@]}"; do
      _rest="${MODULES[$i]#*|}"; _name="${_rest%|*}"
      _mark=" "; [[ "${SEL[$i]}" -eq 1 ]] && _mark="x"
      printf '  [%s] %d. %s\n' "$_mark" "$((i+1))" "$_name"
    done
    printf '\n输入序号切换（如: 1 3 4），a全选，n全不选，q退出，直接回车开始: '
    read -r _ans || break
    case "$_ans" in
      "") break ;;
      q|Q) log_info "已取消。"; exit 0 ;;
      a|A) for i in "${!SEL[@]}"; do SEL[$i]=1; done ;;
      n|N) for i in "${!SEL[@]}"; do SEL[$i]=0; done ;;
      *)   for _t in $_ans; do
             [[ "$_t" =~ ^[1-9][0-9]*$ && $_t -le ${#SEL[@]} ]] && SEL[$((_t-1))]=$((1 - SEL[$((_t-1))]))
           done ;;
    esac
    echo
  done
fi

for i in "${!MODULES[@]}"; do
  [[ "${SEL[$i]}" -eq 1 ]] || continue
  _file="${MODULES[$i]%%|*}"; _rest="${MODULES[$i]#*|}"; _name="${_rest%|*}"
  log_step "[$((i+1))/${#MODULES[@]}] $_name"
  export BASE_DIR IS_CN SERVER_COUNTRY OS_ID OS_ID_LIKE OS_VERSION OS_VERSION_MAJOR OS_CODENAME OS_ARCH ARCH_DEB ARCH_NODE OS_FAMILY PKG_MGR INSTALL_DOCKER AUTO_YES GH_ACTIVE_PROXY GH_PROXY_CHECKED
  bash -c 'set -euo pipefail; . "$1"; . "$2"; run_module' _ "${BASE_DIR}/lib/common.sh" "${BASE_DIR}/modules/${_file}"
done

log_ok "全部已选任务执行完毕！运行 zhmon 可打开中文资源管理器。"
