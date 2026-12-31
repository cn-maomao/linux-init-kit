#!/usr/bin/env bash
# 模块 06：安装中文界面资源管理器 zhmon 与 GitHub 直链读取工具 ghfetch

run_module() {
  need_root
  local root_dir="${BASE_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

  if ! has_cmd python3; then
    log_info "正在安装 python3..."
    pkg_install python3
  fi

  # 确认 curses 模块可用（绝大多数 Python 3 自带）
  if ! python3 -c "import curses" >/dev/null 2>&1; then
    log_warn "当前 Python 缺少 curses 支持，尝试安装相关依赖..."
    if [[ "$OS_FAMILY" == "debian" ]]; then
      pkg_install libncursesw6 || pkg_install libncurses5 || true
    else
      pkg_install ncurses-libs || true
    fi
  fi

  $SUDO install -m 755 "${root_dir}/tools/zhmon.py" /usr/local/bin/zhmon
  log_ok "已安装中文资源管理器: /usr/local/bin/zhmon（直接输入 zhmon 启动）"

  # 同步部署 ghfetch 全局命令
  $SUDO mkdir -p /usr/local/lib/linux-init-kit
  $SUDO install -m 644 "${root_dir}/lib/common.sh" /usr/local/lib/linux-init-kit/common.sh
  $SUDO tee /usr/local/bin/ghfetch >/dev/null <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
. /usr/local/lib/linux-init-kit/common.sh
OUT=""; MODE="auto"; URL_ONLY=0; TARGET=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -o|--out)      OUT="${2:?}"; shift 2 ;;
    -p|--proxy)    MODE="proxy"; shift ;;
    -d|--direct)   MODE="direct"; shift ;;
    -u|--url-only) URL_ONLY=1; shift ;;
    -h|--help)     echo "用法: ghfetch [-o 文件] [-p 强制镜像] [-d 强制直连] [-u 仅输出链接] <GitHub URL/简写>"; exit 0 ;;
    *)             TARGET="$1"; shift ;;
  esac
done
[[ -z "$TARGET" ]] && { echo "缺少目标参数（-h 查看帮助）" >&2; exit 1; }
detect_region
RAW="$(gh_normalize_url "$TARGET")"
if [[ "$URL_ONLY" -eq 1 ]]; then
  if [[ "$MODE" == "proxy" || ( "$MODE" == "auto" && "$IS_CN" -eq 1 ) ]]; then
    gh_pick_proxy force; echo "${GH_ACTIVE_PROXY}${RAW}"
  else
    echo "$RAW"
  fi
  exit 0
fi
gh_fetch "$RAW" "$OUT" "$MODE"
EOF
  $SUDO chmod 755 /usr/local/bin/ghfetch
  log_ok "已安装 GitHub 直链读取命令: /usr/local/bin/ghfetch"
}
