#!/usr/bin/env bash
# 模块 02：ZRAM 内存压缩自动配置与 VM 参数调优（兼容 Debian/Ubuntu/CentOS/Rocky/Alma）

run_module() {
  need_root

  local mem_kb mem_mb zram_mb
  mem_kb="$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)"
  mem_mb=$(( mem_kb / 1024 ))

  if [[ -n "${ZRAM_SIZE_MB:-}" ]]; then
    zram_mb="$ZRAM_SIZE_MB"
  elif (( mem_mb <= 2048 )); then
    zram_mb="$mem_mb"
  elif (( mem_mb <= 8192 )); then
    zram_mb=$(( mem_mb * 3 / 4 ))
  else
    zram_mb=$(( mem_mb / 2 ))
    (( zram_mb > 16384 )) && zram_mb=16384
  fi

  log_info "物理内存: ${mem_mb} MiB，计划配置 ZRAM 大小: ${zram_mb} MiB"

  if ! $SUDO modprobe zram 2>/dev/null; then
    if [[ ! -e /sys/class/zram-control && ! -e /dev/zram0 ]]; then
      log_warn "当前环境无法加载 zram 内核模块（常见于 OpenVZ/LXC/无特权容器），已跳过。"
      return 0
    fi
  fi

  # 写入通用启停脚本
  $SUDO tee /usr/local/sbin/setup-zram.sh >/dev/null <<EOF
#!/usr/bin/env bash
set -euo pipefail
ZRAM_MB="${zram_mb}"
ZRAM_BYTES=\$(( ZRAM_MB * 1024 * 1024 ))
PRIO="\${ZRAM_PRIO:-100}"

action="\${1:-start}"
if [[ "\$action" == "stop" ]]; then
  if swapon --show=NAME --noheadings | grep -qx '/dev/zram0'; then
    swapoff /dev/zram0 || true
  fi
  [[ -w /sys/block/zram0/reset ]] && echo 1 > /sys/block/zram0/reset || true
  exit 0
fi

modprobe zram 2>/dev/null || true
if [[ ! -e /dev/zram0 && -w /sys/class/zram-control/hot_add ]]; then
  cat /sys/class/zram-control/hot_add >/dev/null
fi
[[ -b /dev/zram0 ]] || { echo "找不到 /dev/zram0" >&2; exit 1; }

# 若已启用则先重置
if swapon --show=NAME --noheadings | grep -qx '/dev/zram0'; then
  swapoff /dev/zram0 || true
fi
[[ -w /sys/block/zram0/reset ]] && echo 1 > /sys/block/zram0/reset || true

# 优选压缩算法：zstd > lz4 > lzo-rle > lzo
if [[ -r /sys/block/zram0/comp_algorithm ]]; then
  avail="\$(cat /sys/block/zram0/comp_algorithm)"
  for alg in zstd lz4 lzo-rle lzo; do
    if [[ "\$avail" == *"\$alg"* ]]; then
      echo "\$alg" > /sys/block/zram0/comp_algorithm 2>/dev/null && break || true
    fi
  done
fi

echo "\$ZRAM_BYTES" > /sys/block/zram0/disksize
mkswap /dev/zram0 >/dev/null
swapon -p "\$PRIO" /dev/zram0
EOF
  $SUDO chmod 755 /usr/local/sbin/setup-zram.sh

  # 注册 systemd 服务（若宿主机使用 systemd）
  if has_cmd systemctl && [[ -d /run/systemd/system ]]; then
    $SUDO tee /etc/systemd/system/zram-swap.service >/dev/null <<'EOF'
[Unit]
Description=ZRAM compressed swap device
After=local-fs.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/setup-zram.sh start
ExecStop=/usr/local/sbin/setup-zram.sh stop

[Install]
WantedBy=multi-user.target
EOF
    $SUDO systemctl daemon-reload
    $SUDO systemctl enable zram-swap.service >/dev/null 2>&1 || true
    $SUDO systemctl restart zram-swap.service
  else
    $SUDO /usr/local/sbin/setup-zram.sh start
  fi

  # VM 内核参数调优（仅写入当前内核支持的参数）
  local sysctl_file="/etc/sysctl.d/99-zram.conf"
  {
    echo "# 由 linux-init-kit 生成的 ZRAM 内存调优"
    [[ -w /proc/sys/vm/swappiness ]]             && echo "vm.swappiness = 100"
    [[ -w /proc/sys/vm/page-cluster ]]           && echo "vm.page-cluster = 0"
    [[ -w /proc/sys/vm/watermark_boost_factor ]] && echo "vm.watermark_boost_factor = 0"
    [[ -w /proc/sys/vm/watermark_scale_factor ]] && echo "vm.watermark_scale_factor = 125"
  } | $SUDO tee "$sysctl_file" >/dev/null
  $SUDO sysctl -p "$sysctl_file" >/dev/null 2>&1 || true

  local alg_now="unknown"
  [[ -r /sys/block/zram0/comp_algorithm ]] && alg_now="$(grep -oE '\[[^]]+\]' /sys/block/zram0/comp_algorithm || cat /sys/block/zram0/comp_algorithm)"
  log_ok "ZRAM 已启用：大小 ${zram_mb} MiB，压缩算法 ${alg_now}"
  swapon --show 2>/dev/null || true
}
