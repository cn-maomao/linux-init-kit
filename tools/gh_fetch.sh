#!/usr/bin/env bash
# GitHub 仓库文件直链快速读取/下载工具（自动判断国内镜像加速）
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
. "${SCRIPT_DIR}/../lib/common.sh"

usage() {
  cat <<'EOF'
用法:
  gh_fetch.sh [选项] <GitHub URL 或 owner/repo[@branch]:path>

选项:
  -o, --out <FILE>   保存到指定文件（默认输出到标准输出）
  -p, --proxy        强制优先使用 GitHub 加速镜像
  -d, --direct       强制直连，不使用镜像
  -u, --url-only     仅输出规范化后的 raw 直链（以及推荐的加速链接）
  -h, --help         显示帮助

示例:
  gh_fetch.sh https://github.com/torvalds/linux/blob/master/README
  gh_fetch.sh owner/repo@main:install.sh -o /tmp/install.sh
  gh_fetch.sh -u owner/repo:README.md
  gh_fetch.sh -p https://raw.githubusercontent.com/user/repo/main/cfg.yml
EOF
}

OUT=""
MODE="auto"
URL_ONLY=0
TARGET=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    -o|--out)      OUT="${2:?缺少输出文件路径}"; shift 2 ;;
    -p|--proxy)    MODE="proxy"; shift ;;
    -d|--direct)   MODE="direct"; shift ;;
    -u|--url-only) URL_ONLY=1; shift ;;
    -h|--help)     usage; exit 0 ;;
    -*)            die "未知选项: $1（使用 -h 查看帮助）" ;;
    *)             TARGET="$1"; shift ;;
  esac
done

[[ -z "$TARGET" ]] && { usage; exit 1; }

detect_region

RAW_URL="$(gh_normalize_url "$TARGET")"

# 如果简写未带 @branch 且使用默认 main 失败，自动回退 master
try_fetch() {
  local target_url="$1"
  if [[ "$URL_ONLY" -eq 1 ]]; then
    if [[ "$MODE" == "direct" ]]; then
      echo "$target_url"
    elif [[ "$MODE" == "proxy" ]]; then
      gh_pick_proxy force
      echo "${GH_ACTIVE_PROXY}${target_url}"
    else
      if [[ "$IS_CN" -eq 1 ]]; then
        gh_pick_proxy force
        echo "${GH_ACTIVE_PROXY}${target_url}"
      else
        echo "$target_url"
      fi
    fi
    return 0
  fi
  gh_fetch "$target_url" "$OUT" "$MODE"
}

if ! try_fetch "$RAW_URL"; then
  if [[ "$TARGET" != *@* && "$TARGET" == *:* && "$RAW_URL" == */main/* ]]; then
    ALT_URL="${RAW_URL/\/main\//\/master\/}"
    log_warn "main 分支读取失败，尝试 master 分支: $ALT_URL" >&2
    if ! try_fetch "$ALT_URL"; then
      die "无法读取 GitHub 文件: $TARGET"
    fi
  else
    die "无法读取 GitHub 文件: $TARGET"
  fi
fi

if [[ -n "$OUT" ]]; then
  log_ok "已保存到: $OUT（区域: ${SERVER_COUNTRY}，镜像: ${GH_ACTIVE_PROXY:-直连}）" >&2
fi
