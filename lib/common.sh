#!/usr/bin/env bash
# 公共函数库：日志、系统探测、国内外IP判定、测速、GitHub直链加速

if [[ -n "${__LIK_COMMON_LOADED:-}" ]]; then
  return 0
fi
__LIK_COMMON_LOADED=1

# 颜色定义（非终端自动关闭）
if [[ -t 1 ]]; then
  C_RED='\033[31m'; C_GREEN='\033[32m'; C_YELLOW='\033[33m'
  C_BLUE='\033[34m'; C_CYAN='\033[36m'; C_BOLD='\033[1m'; C_RST='\033[0m'
else
  C_RED=''; C_GREEN=''; C_YELLOW=''; C_BLUE=''; C_CYAN=''; C_BOLD=''; C_RST=''
fi

log_info() { printf '%b[信息]%b %s\n' "$C_BLUE" "$C_RST" "$*"; }
log_ok()   { printf '%b[成功]%b %s\n' "$C_GREEN" "$C_RST" "$*"; }
log_warn() { printf '%b[警告]%b %s\n' "$C_YELLOW" "$C_RST" "$*"; }
log_err()  { printf '%b[错误]%b %s\n' "$C_RED" "$C_RST" "$*" >&2; }
log_step() { printf '\n%b%b==> %s%b\n' "$C_BOLD" "$C_CYAN" "$*" "$C_RST"; }
die()      { log_err "$*"; exit 1; }

has_cmd() { command -v "$1" >/dev/null 2>&1; }

# 权限封装
if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
  SUDO=""
elif has_cmd sudo; then
  SUDO="sudo"
else
  SUDO=""
fi

need_root() {
  if [[ "${EUID:-$(id -u)}" -ne 0 && -z "$SUDO" ]]; then
    die "需要 root 权限或 sudo 命令才能执行系统级修改。"
  fi
}

# HTTP 请求封装（优先 curl，回退 wget）
http_get_text() {
  local url="$1" timeout="${2:-4}"
  if has_cmd curl; then
    curl -fsSL --connect-timeout "$timeout" --max-time "$((timeout * 2))" "$url" 2>/dev/null
  elif has_cmd wget; then
    wget -qO- --timeout="$timeout" --tries=1 "$url" 2>/dev/null
  else
    return 1
  fi
}

http_download() {
  local url="$1" dest="$2" timeout="${3:-10}"
  if has_cmd curl; then
    curl -fsSL --connect-timeout "$timeout" --max-time "$((timeout * 12))" -o "$dest" "$url"
  elif has_cmd wget; then
    wget -q --timeout="$timeout" --tries=2 -O "$dest" "$url"
  else
    die "缺少 curl 或 wget，无法下载文件。"
  fi
}

# 系统与包管理器探测
OS_ID=""; OS_ID_LIKE=""; OS_VERSION=""; OS_VERSION_MAJOR=""; OS_CODENAME=""
OS_ARCH=""; ARCH_DEB=""; ARCH_NODE=""; OS_FAMILY=""; PKG_MGR=""

detect_os() {
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    OS_ID="${ID:-unknown}"
    OS_ID_LIKE="${ID_LIKE:-}"
    OS_VERSION="${VERSION_ID:-}"
    OS_VERSION_MAJOR="${OS_VERSION%%.*}"
    OS_CODENAME="${VERSION_CODENAME:-${UBUNTU_CODENAME:-}}"
  elif [[ -r /etc/redhat-release ]]; then
    OS_ID="centos"
    OS_VERSION="$(grep -oE '[0-9]+(\.[0-9]+)?' /etc/redhat-release | head -n1)"
    OS_VERSION_MAJOR="${OS_VERSION%%.*}"
  else
    die "无法识别当前 Linux 发行版（缺少 /etc/os-release）。"
  fi

  local raw_arch
  raw_arch="$(uname -m)"
  case "$raw_arch" in
    x86_64|amd64)  OS_ARCH="x86_64";  ARCH_DEB="amd64"; ARCH_NODE="x64" ;;
    aarch64|arm64) OS_ARCH="aarch64"; ARCH_DEB="arm64"; ARCH_NODE="arm64" ;;
    armv7l|armhf)  OS_ARCH="armv7l";  ARCH_DEB="armhf"; ARCH_NODE="armv7l" ;;
    *)             OS_ARCH="$raw_arch"; ARCH_DEB="$raw_arch"; ARCH_NODE="$raw_arch" ;;
  esac

  case "$OS_ID $OS_ID_LIKE" in
    *debian*|*ubuntu*|*linuxmint*|*kali*|*deepin*|*raspbian*|*uos*|*pop*)
      OS_FAMILY="debian"
      PKG_MGR="apt"
      ;;
    *rhel*|*centos*|*rocky*|*almalinux*|*fedora*|*ol*|*anolis*|*opencloudos*|*openeuler*|*amzn*)
      OS_FAMILY="rhel"
      if has_cmd dnf; then PKG_MGR="dnf"; else PKG_MGR="yum"; fi
      ;;
    *)
      if has_cmd apt-get; then
        OS_FAMILY="debian"; PKG_MGR="apt"
      elif has_cmd dnf; then
        OS_FAMILY="rhel"; PKG_MGR="dnf"
      elif has_cmd yum; then
        OS_FAMILY="rhel"; PKG_MGR="yum"
      else
        die "暂不支持的系统系列：$OS_ID（需要 apt / dnf / yum）"
      fi
      ;;
  esac

  # Debian/Ubuntu 代号兜底
  if [[ "$OS_FAMILY" == "debian" && -z "$OS_CODENAME" ]]; then
    if has_cmd lsb_release; then
      OS_CODENAME="$(lsb_release -cs 2>/dev/null || true)"
    fi
    if [[ -z "$OS_CODENAME" && -r /etc/apt/sources.list ]]; then
      OS_CODENAME="$(awk '/^deb /{print $3; exit}' /etc/apt/sources.list | cut -d- -f1)"
    fi
  fi
}

# 包管理操作封装
pkg_update() {
  need_root
  if [[ "$PKG_MGR" == "apt" ]]; then
    $SUDO env DEBIAN_FRONTEND=noninteractive apt-get update -qq
  elif [[ "$PKG_MGR" == "dnf" ]]; then
    $SUDO dnf makecache -q || true
  else
    $SUDO yum makecache fast -q || $SUDO yum makecache -q || true
  fi
}

pkg_install() {
  need_root
  [[ $# -eq 0 ]] && return 0
  if [[ "$PKG_MGR" == "apt" ]]; then
    $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$@"
  elif [[ "$PKG_MGR" == "dnf" ]]; then
    $SUDO dnf install -y -q "$@"
  else
    $SUDO yum install -y -q "$@"
  fi
}

# 确保 curl/ca-certificates 可用（探测 IP 和 GitHub 下载需要）
ensure_net_tools() {
  if has_cmd curl || has_cmd wget; then
    return 0
  fi
  log_info "正在安装基础下载工具 curl..."
  pkg_update || true
  pkg_install curl ca-certificates || true
}

# 国内外 IP 探测
IS_CN="${IS_CN:-}"
SERVER_COUNTRY="${SERVER_COUNTRY:-}"

detect_region() {
  if [[ -n "${FORCE_REGION:-}" ]]; then
    case "$FORCE_REGION" in
      cn|CN) IS_CN=1; SERVER_COUNTRY="CN(手动指定)"; return 0 ;;
      global|GLOBAL|intl) IS_CN=0; SERVER_COUNTRY="GLOBAL(手动指定)"; return 0 ;;
    esac
  fi
  if [[ -n "$IS_CN" ]]; then return 0; fi

  local code="" body=""
  # 1) ip-api.com
  body="$(http_get_text 'http://ip-api.com/line/?fields=countryCode' 3 || true)"
  code="$(printf '%s' "$body" | tr -d '[:space:]' | tr '[:lower:]' '[:upper:]')"
  if [[ "$code" =~ ^[A-Z]{2}$ ]]; then
    SERVER_COUNTRY="$code"
    [[ "$code" == "CN" ]] && IS_CN=1 || IS_CN=0
    return 0
  fi

  # 2) ifconfig.co
  body="$(http_get_text 'https://ifconfig.co/country-iso' 3 || true)"
  code="$(printf '%s' "$body" | tr -d '[:space:]' | tr '[:lower:]' '[:upper:]')"
  if [[ "$code" =~ ^[A-Z]{2}$ ]]; then
    SERVER_COUNTRY="$code"
    [[ "$code" == "CN" ]] && IS_CN=1 || IS_CN=0
    return 0
  fi

  # 3) ipinfo.io
  body="$(http_get_text 'https://ipinfo.io/country' 3 || true)"
  code="$(printf '%s' "$body" | tr -d '[:space:]' | tr '[:lower:]' '[:upper:]')"
  if [[ "$code" =~ ^[A-Z]{2}$ ]]; then
    SERVER_COUNTRY="$code"
    [[ "$code" == "CN" ]] && IS_CN=1 || IS_CN=0
    return 0
  fi

  # 4) 兜底：对比阿里云与 GitHub 连通耗时
  local t_cn="99" t_gh="99"
  if has_cmd curl; then
    t_cn="$(curl -o /dev/null -sS --connect-timeout 2 --max-time 3 -w '%{time_connect}' 'https://mirrors.aliyun.com' 2>/dev/null || echo 99)"
    t_gh="$(curl -o /dev/null -sS --connect-timeout 2 --max-time 3 -w '%{time_connect}' 'https://github.com' 2>/dev/null || echo 99)"
    if awk -v a="$t_cn" -v b="$t_gh" 'BEGIN{exit !(a<0.15 && (b>0.35 || b>=99))}'; then
      IS_CN=1; SERVER_COUNTRY="CN(延迟推断)"
    else
      IS_CN=0; SERVER_COUNTRY="UNKNOWN(延迟推断)"
    fi
  else
    IS_CN=0; SERVER_COUNTRY="UNKNOWN"
  fi
}

# 镜像站测速：传入 "名称|URL" 列表，输出 "名称|URL|毫秒" 中最快的一项
pick_fastest_mirror() {
  local best_ms=999999 best_entry="" entry name url sec ms
  for entry in "$@"; do
    name="${entry%%|*}"
    url="${entry#*|}"
    if has_cmd curl; then
      sec="$(curl -o /dev/null -fsSL --connect-timeout 2 --max-time 4 -w '%{time_total}' "$url" 2>/dev/null || echo '')"
      if [[ -z "$sec" ]]; then
        log_warn "  测速超时/失败: $name ($url)" >&2
        continue
      fi
      ms="$(awk -v s="$sec" 'BEGIN{printf "%d", s*1000}')"
    else
      ms=500
    fi
    printf '  %-18s %4d ms  (%s)\n' "$name" "$ms" "$url" >&2
    if (( ms < best_ms )); then
      best_ms="$ms"
      best_entry="$name|$url|$ms"
    fi
  done
  [[ -n "$best_entry" ]] && printf '%s\n' "$best_entry"
}

# GitHub 代理候选池（仅在国内或直连失败时启用）
GH_PROXY_LIST=(
  "https://ghfast.top/"
  "https://v4.gh-proxy.org/"
  "https://gh-proxy.com/"
  "https://ghproxy.net/"
  "https://mirror.ghproxy.com/"
)
GH_ACTIVE_PROXY="${GH_ACTIVE_PROXY:-}"
GH_PROXY_CHECKED="${GH_PROXY_CHECKED:-0}"

# 规范化 GitHub 仓库文件 URL -> raw 直链
# 支持输入：
#   1) https://github.com/owner/repo/blob/branch/path
#   2) https://raw.githubusercontent.com/owner/repo/branch/path
#   3) https://github.com/owner/repo/releases/download/...
#   4) owner/repo@branch:path/to/file
#   5) owner/repo:path/to/file (默认 main)
gh_normalize_url() {
  local input="$1"
  case "$input" in
    https://ghfast.top/*|https://v4.gh-proxy.org/*|https://gh-proxy.com/*|https://ghproxy.net/*|https://mirror.ghproxy.com/*)
      printf '%s\n' "$input" ;;
    https://github.com/*/blob/*)
      printf '%s\n' "$input" | sed -E 's#^https://github\.com/([^/]+/[^/]+)/blob/(.+)$#https://raw.githubusercontent.com/\1/\2#' ;;
    https://raw.githubusercontent.com/*|https://github.com/*/releases/*|https://github.com/*/archive/*|https://api.github.com/*|http://*|https://*)
      printf '%s\n' "$input" ;;
    *@*:*)
      local repo="${input%%@*}" rest="${input#*@}"
      local branch="${rest%%:*}" fpath="${rest#*:}"
      fpath="${fpath#/}"
      printf 'https://raw.githubusercontent.com/%s/%s/%s\n' "$repo" "$branch" "$fpath" ;;
    *:*)
      local repo="${input%%:*}" fpath="${input#*:}"
      fpath="${fpath#/}"
      printf 'https://raw.githubusercontent.com/%s/main/%s\n' "$repo" "$fpath" ;;
    *)
      printf '%s\n' "$input" ;;
  esac
}

# 智能选择 GitHub 代理前缀（国内IP优先测速，国外IP默认直连）
gh_pick_proxy() {
  local force_proxy="${1:-auto}"
  if [[ "$force_proxy" == "off" || "$force_proxy" == "direct" ]]; then
    GH_ACTIVE_PROXY=""
    GH_PROXY_CHECKED=1
    return 0
  fi
  if [[ "$GH_PROXY_CHECKED" -eq 1 && "$force_proxy" == "auto" ]]; then
    return 0
  fi

  detect_region
  if [[ "$force_proxy" == "auto" && "$IS_CN" -eq 0 ]]; then
    # 国外服务器先快速探测直连
    if http_get_text 'https://raw.githubusercontent.com/github/gitignore/main/README.md' 3 >/dev/null; then
      GH_ACTIVE_PROXY=""
      GH_PROXY_CHECKED=1
      return 0
    fi
  fi

  local probe='https://raw.githubusercontent.com/github/gitignore/main/README.md'
  local best_ms=999999 best_proxy="" p sec ms
  for p in "${GH_PROXY_LIST[@]}"; do
    if has_cmd curl; then
      sec="$(curl -o /dev/null -fsSL --connect-timeout 2 --max-time 4 -w '%{time_total}' "${p}${probe}" 2>/dev/null || echo '')"
      [[ -z "$sec" ]] && continue
      ms="$(awk -v s="$sec" 'BEGIN{printf "%d", s*1000}')"
      if (( ms < best_ms )); then
        best_ms="$ms"
        best_proxy="$p"
      fi
    elif http_get_text "${p}${probe}" 3 >/dev/null; then
      best_proxy="$p"
      break
    fi
  done

  GH_ACTIVE_PROXY="$best_proxy"
  GH_PROXY_CHECKED=1
}

# 快速读取 GitHub 文件直链（输出到 stdout 或保存到文件）
# 用法: gh_fetch <url或owner/repo@branch:path> [输出文件路径] [auto|proxy|direct]
gh_fetch() {
  local raw_input="$1" out="${2:-}" mode="${3:-auto}"
  local url proxied
  url="$(gh_normalize_url "$raw_input")"

  # 若已是代理前缀则直接下载
  case "$url" in
    https://ghfast.top/*|https://v4.gh-proxy.org/*|https://gh-proxy.com/*|https://ghproxy.net/*|https://mirror.ghproxy.com/*)
      if [[ -n "$out" ]]; then http_download "$url" "$out"; else http_get_text "$url" 8; fi
      return $?
      ;;
  esac

  local is_gh=0
  case "$url" in
    https://github.com/*|https://raw.githubusercontent.com/*|https://gist.githubusercontent.com/*)
      is_gh=1 ;;
  esac

  if [[ "$is_gh" -eq 0 ]]; then
    if [[ -n "$out" ]]; then http_download "$url" "$out"; else http_get_text "$url" 8; fi
    return $?
  fi

  local try_urls=()
  if [[ "$mode" == "direct" ]]; then
    try_urls=("$url")
  elif [[ "$mode" == "proxy" ]]; then
    gh_pick_proxy force
    [[ -n "$GH_ACTIVE_PROXY" ]] && try_urls+=("${GH_ACTIVE_PROXY}${url}")
    local p
    for p in "${GH_PROXY_LIST[@]}"; do
      [[ "$p" != "$GH_ACTIVE_PROXY" ]] && try_urls+=("${p}${url}")
    done
    try_urls+=("$url")
  else
    detect_region
    if [[ "$IS_CN" -eq 1 ]]; then
      gh_pick_proxy force
      [[ -n "$GH_ACTIVE_PROXY" ]] && try_urls+=("${GH_ACTIVE_PROXY}${url}")
      local p
      for p in "${GH_PROXY_LIST[@]}"; do
        [[ "$p" != "$GH_ACTIVE_PROXY" ]] && try_urls+=("${p}${url}")
      done
      try_urls+=("$url")
    else
      try_urls=("$url")
      local p
      for p in "${GH_PROXY_LIST[@]}"; do
        try_urls+=("${p}${url}")
      done
    fi
  fi

  for proxied in "${try_urls[@]}"; do
    if [[ -n "$out" ]]; then
      if http_download "$proxied" "$out" 8 2>/dev/null; then
        return 0
      fi
    else
      if http_get_text "$proxied" 6; then
        return 0
      fi
    fi
  done

  return 1
}

# 生成带时间戳的备份路径
backup_file() {
  local f="$1"
  [[ -e "$f" ]] || return 0
  local bak="${f}.bak.$(date +%Y%m%d%H%M%S)"
  $SUDO cp -a "$f" "$bak"
  log_info "已备份: $f -> $bak"
}
