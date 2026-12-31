#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
zhmon - 中文终端系统资源管理器（参考 htop 设计）
纯 Python 3 标准库 + curses，零第三方依赖，兼容 Debian/Ubuntu/CentOS/Rocky/AlmaLinux。

快捷键：
  ↑/↓/PgUp/PgDn/Home/End      移动光标
  Enter / i                    查看进程详情
  /  或 F3                     按关键字搜索过滤进程（Esc 清除）
  F5 或 T                      切换树状视图
  F6 或 s                      打开排序字段菜单（C=CPU M=内存 P=PID N=时间）
  r                            正序/倒序切换
  F9 或 k                      向选中进程发送信号（SIGTERM/SIGKILL 等）
  H                            显示/隐藏内核线程
  Space                        暂停/恢复刷新
  + / -                        加快/减慢刷新间隔
  F1 / h / ?                   显示中文帮助面板
  q / F10                      退出
"""

import argparse
import curses
import locale
import os
import pwd
import re
import signal
import sys
import time
import unicodedata

try:
    locale.setlocale(locale.LC_ALL, "")
except Exception:
    pass


# ---------------------------------------------------------------------------
# 中文宽字符排版工具
# ---------------------------------------------------------------------------
def char_width(ch: str) -> int:
    if not ch:
        return 0
    if ord(ch) < 32 or ord(ch) == 127:
        return 0
    if unicodedata.combining(ch):
        return 0
    eaw = unicodedata.east_asian_width(ch)
    return 2 if eaw in ("W", "F") else 1


def display_width(text: str) -> int:
    return sum(char_width(c) for c in text)


def truncate_cjk(text: str, max_w: int) -> str:
    if max_w <= 0:
        return ""
    cur = 0
    out = []
    for ch in text:
        w = char_width(ch)
        if cur + w > max_w:
            break
        out.append(ch)
        cur += w
    return "".join(out)


def pad_cjk(text: str, width: int, align: str = "left") -> str:
    t = truncate_cjk(text, width)
    dw = display_width(t)
    gap = max(0, width - dw)
    if align == "right":
        return " " * gap + t
    if align == "center":
        left = gap // 2
        return " " * left + t + " " * (gap - left)
    return t + " " * gap


def fmt_bytes(b: float) -> str:
    units = ["B", "K", "M", "G", "T", "P"]
    val = float(max(0.0, b))
    for u in units:
        if val < 1024.0 or u == units[-1]:
            if u == "B":
                return f"{int(val)}{u}"
            return f"{val:.1f}{u}" if val < 100 else f"{val:.0f}{u}"
        val /= 1024.0
    return f"{val:.0f}P"


def fmt_rate(bps: float) -> str:
    return fmt_bytes(bps) + "/s"


def fmt_uptime(sec: float) -> str:
    sec = int(max(0, sec))
    days, rem = divmod(sec, 86400)
    hours, rem = divmod(rem, 3600)
    mins, secs = divmod(rem, 60)
    if days > 0:
        return f"{days}天 {hours:02d}:{mins:02d}:{secs:02d}"
    return f"{hours:02d}:{mins:02d}:{secs:02d}"


def fmt_proc_time(sec: float) -> str:
    sec = max(0.0, sec)
    hours, rem = divmod(int(sec), 3600)
    mins, secs = divmod(rem, 60)
    if hours > 0:
        return f"{hours}h{mins:02d}:{secs:02d}"
    frac = int((sec - int(sec)) * 100)
    return f"{mins:02d}:{secs:02d}.{frac:02d}"


STATE_MAP = {
    "R": "运行",
    "S": "睡眠",
    "D": "等待",
    "Z": "僵尸",
    "T": "停止",
    "t": "追踪",
    "I": "空闲",
    "W": "换页",
    "X": "死亡",
}


# ---------------------------------------------------------------------------
# /proc 数据采集器
# ---------------------------------------------------------------------------
class SysMonitor:
    def __init__(self):
        self.hz = os.sysconf(os.sysconf_names.get("SC_CLK_TCK", "SC_CLK_TCK"))
        self.page_size = os.sysconf(os.sysconf_names.get("SC_PAGE_SIZE", "SC_PAGE_SIZE"))
        self.prev_cpu = {}
        self.prev_total_ticks = 0
        self.prev_proc_ticks = {}
        self.prev_net = None
        self.prev_net_ts = 0.0
        self.uid_cache = {}
        self.mem_total_kb = 1
        self.hostname = os.uname().nodename
        self.kernel = os.uname().release
        self.arch = os.uname().machine

    def get_user(self, uid: int) -> str:
        if uid in self.uid_cache:
            return self.uid_cache[uid]
        try:
            name = pwd.getpwuid(uid).pw_name
        except KeyError:
            name = str(uid)
        self.uid_cache[uid] = name
        return name

    def read_cpu(self):
        stats = {}
        try:
            with open("/proc/stat", "r", encoding="utf-8", errors="replace") as f:
                for line in f:
                    if not line.startswith("cpu"):
                        break
                    parts = line.split()
                    key = parts[0]
                    vals = [int(x) for x in parts[1:]]
                    while len(vals) < 8:
                        vals.append(0)
                    stats[key] = vals
        except OSError:
            return {}, 0

        result = {}
        total_delta_all = 0
        for key, vals in stats.items():
            prev = self.prev_cpu.get(key)
            if prev is None:
                result[key] = (0.0, 0.0, 0.0, 0.0)
                continue
            d = [max(0, vals[i] - prev[i]) for i in range(8)]
            total = sum(d)
            if key == "cpu":
                total_delta_all = total
            if total <= 0:
                result[key] = (0.0, 0.0, 0.0, 0.0)
            else:
                user = (d[0] + d[1]) / total * 100.0
                sys_p = (d[2] + d[5] + d[6]) / total * 100.0
                iow = d[4] / total * 100.0
                busy = min(100.0, max(0.0, (total - d[3] - d[4]) / total * 100.0))
                result[key] = (busy, user, sys_p, iow)

        self.prev_cpu = stats
        return result, total_delta_all

    def read_mem(self):
        info = {}
        try:
            with open("/proc/meminfo", "r", encoding="utf-8", errors="replace") as f:
                for line in f:
                    parts = line.split(":")
                    if len(parts) < 2:
                        continue
                    k = parts[0].strip()
                    v = int(parts[1].strip().split()[0])
                    info[k] = v
        except OSError:
            pass

        total = max(1, info.get("MemTotal", 1))
        self.mem_total_kb = total
        free = info.get("MemFree", 0)
        buffers = info.get("Buffers", 0)
        cached = info.get("Cached", 0) + info.get("SReclaimable", 0) - info.get("Shmem", 0)
        cached = max(0, cached)
        avail = info.get("MemAvailable", free + buffers + cached)
        used = max(0, total - avail)
        swap_total = info.get("SwapTotal", 0)
        swap_free = info.get("SwapFree", 0)
        swap_used = max(0, swap_total - swap_free)

        zram = self.read_zram()
        return {
            "total": total * 1024,
            "used": used * 1024,
            "buffers": buffers * 1024,
            "cached": cached * 1024,
            "avail": avail * 1024,
            "swap_total": swap_total * 1024,
            "swap_used": swap_used * 1024,
            "zram": zram,
        }

    def read_zram(self):
        """读取 ZRAM 压缩设备统计信息（orig / compr / mem_used）"""
        orig = compr = mem_used = disk = 0
        alg = ""
        try:
            for name in sorted(os.listdir("/sys/block")):
                if not name.startswith("zram"):
                    continue
                base = os.path.join("/sys/block", name)
                ds_path = os.path.join(base, "disksize")
                if not os.path.isfile(ds_path):
                    continue
                with open(ds_path, "r") as f:
                    d = int(f.read().strip() or 0)
                if d <= 0:
                    continue
                disk += d
                mm_path = os.path.join(base, "mm_stat")
                if os.path.isfile(mm_path):
                    with open(mm_path, "r") as f:
                        nums = f.read().split()
                    if len(nums) >= 3:
                        orig += int(nums[0])
                        compr += int(nums[1])
                        mem_used += int(nums[2])
                alg_path = os.path.join(base, "comp_algorithm")
                if not alg and os.path.isfile(alg_path):
                    with open(alg_path, "r") as f:
                        m = re.search(r"\[([^\]]+)\]", f.read())
                        if m:
                            alg = m.group(1)
        except OSError:
            pass
        if disk <= 0:
            return None
        ratio = (orig / mem_used) if mem_used > 0 else 0.0
        return {
            "disk": disk,
            "orig": orig,
            "compr": compr,
            "mem_used": mem_used,
            "ratio": ratio,
            "alg": alg or "?",
        }

    def read_load_uptime(self):
        load = "0.00 0.00 0.00"
        up = 0.0
        try:
            with open("/proc/loadavg", "r") as f:
                load = " ".join(f.read().split()[:3])
        except OSError:
            pass
        try:
            with open("/proc/uptime", "r") as f:
                up = float(f.read().split()[0])
        except (OSError, ValueError):
            pass
        return load, up

    def read_net_rate(self):
        now = time.monotonic()
        rx = tx = 0
        try:
            with open("/proc/net/dev", "r") as f:
                for line in f.readlines()[2:]:
                    if ":" not in line:
                        continue
                    iface, rest = line.split(":", 1)
                    iface = iface.strip()
                    if iface == "lo":
                        continue
                    cols = rest.split()
                    if len(cols) >= 9:
                        rx += int(cols[0])
                        tx += int(cols[8])
        except OSError:
            pass

        rx_rate = tx_rate = 0.0
        if self.prev_net is not None and now > self.prev_net_ts:
            dt = now - self.prev_net_ts
            rx_rate = max(0.0, (rx - self.prev_net[0]) / dt)
            tx_rate = max(0.0, (tx - self.prev_net[1]) / dt)
        self.prev_net = (rx, tx)
        self.prev_net_ts = now
        return rx_rate, tx_rate

    def read_disk_root(self):
        try:
            st = os.statvfs("/")
            total = st.f_blocks * st.f_frsize
            avail = st.f_bavail * st.f_frsize
            used = max(0, total - st.f_bfree * st.f_frsize)
            pct = (used / total * 100.0) if total > 0 else 0.0
            return used, total, avail, pct
        except OSError:
            return 0, 1, 0, 0.0

    def read_processes(self, cpu_total_delta: int):
        ncpu = max(1, os.cpu_count() or 1)
        procs = []
        new_ticks = {}
        running_cnt = 0
        thread_cnt = 0

        try:
            entries = os.listdir("/proc")
        except OSError:
            return [], 0, 0

        for name in entries:
            if not name.isdigit():
                continue
            pid = int(name)
            pdir = f"/proc/{pid}"
            try:
                with open(f"{pdir}/stat", "r", encoding="utf-8", errors="replace") as f:
                    stat_txt = f.read()
                lp = stat_txt.find("(")
                rp = stat_txt.rfind(")")
                if lp < 0 or rp < 0:
                    continue
                comm = stat_txt[lp + 1:rp]
                fields = stat_txt[rp + 2:].split()
                if len(fields) < 22:
                    continue
                state = fields[0]
                ppid = int(fields[1])
                utime = int(fields[11])
                stime = int(fields[12])
                nice = int(fields[16])
                threads = int(fields[17])
                rss_pages = int(fields[21])
                tot_ticks = utime + stime
                new_ticks[pid] = tot_ticks

                if state == "R":
                    running_cnt += 1
                thread_cnt += threads

                uid = os.stat(pdir).st_uid
                user = self.get_user(uid)

                rss_bytes = max(0, rss_pages * self.page_size)
                mem_pct = (rss_bytes / (self.mem_total_kb * 1024)) * 100.0

                prev_t = self.prev_proc_ticks.get(pid)
                if prev_t is not None and cpu_total_delta > 0:
                    cpu_pct = max(0.0, (tot_ticks - prev_t) / cpu_total_delta * 100.0 * ncpu)
                else:
                    cpu_pct = 0.0

                # cmdline（内核线程为空）
                is_kthread = False
                try:
                    with open(f"{pdir}/cmdline", "rb") as f:
                        raw_cmd = f.read()
                    if raw_cmd:
                        cmdline = raw_cmd.replace(b"\x00", b" ").decode("utf-8", errors="replace").strip()
                    else:
                        cmdline = f"[{comm}]"
                        is_kthread = True
                except OSError:
                    cmdline = f"[{comm}]"
                    is_kthread = True

                procs.append({
                    "pid": pid,
                    "ppid": ppid,
                    "user": user,
                    "state": state,
                    "cpu": cpu_pct,
                    "mem": mem_pct,
                    "rss": rss_bytes,
                    "threads": threads,
                    "nice": nice,
                    "time": tot_ticks / self.hz,
                    "comm": comm,
                    "cmd": cmdline,
                    "kthread": is_kthread,
                })
            except (OSError, ValueError, IndexError):
                continue

        self.prev_proc_ticks = new_ticks
        return procs, running_cnt, thread_cnt

    def read_proc_detail(self, pid: int):
        pdir = f"/proc/{pid}"
        lines = [f"PID: {pid}"]
        try:
            with open(f"{pdir}/cmdline", "rb") as f:
                cmd = f.read().replace(b"\x00", b" ").decode("utf-8", errors="replace").strip()
            lines.append(f"完整命令: {cmd or '(内核线程/空)'}")
        except OSError:
            lines.append("完整命令: (无权限或已退出)")
        for label, link in (("可执行文件", "exe"), ("工作目录", "cwd"), ("根目录", "root")):
            try:
                lines.append(f"{label}: {os.readlink(f'{pdir}/{link}')}")
            except OSError:
                lines.append(f"{label}: (无法读取)")
        try:
            fds = len(os.listdir(f"{pdir}/fd"))
            lines.append(f"打开文件句柄 (FD): {fds}")
        except OSError:
            lines.append("打开文件句柄 (FD): (无权限)")
        try:
            with open(f"{pdir}/status", "r", encoding="utf-8", errors="replace") as f:
                wanted = {"Name", "State", "PPid", "Threads", "VmSize", "VmRSS", "VmSwap", "Uid", "Gid"}
                for ln in f:
                    k = ln.split(":", 1)[0]
                    if k in wanted:
                        lines.append(ln.strip())
        except OSError:
            pass
        try:
            with open(f"{pdir}/io", "r", encoding="utf-8", errors="replace") as f:
                io_map = {p[0].rstrip(":"): p[1] for p in (ln.split() for ln in f) if len(p) >= 2}
            lines.append(
                f"磁盘 IO: 读取 {fmt_bytes(float(io_map.get('read_bytes', 0)))} / "
                f"写入 {fmt_bytes(float(io_map.get('write_bytes', 0)))}"
            )
        except (OSError, ValueError):
            pass
        return lines

    def snapshot(self):
        cpu, total_delta = self.read_cpu()
        mem = self.read_mem()
        load, uptime = self.read_load_uptime()
        rx_rate, tx_rate = self.read_net_rate()
        disk = self.read_disk_root()
        procs, running, threads = self.read_processes(total_delta)
        return {
            "cpu": cpu,
            "mem": mem,
            "load": load,
            "uptime": uptime,
            "rx": rx_rate,
            "tx": tx_rate,
            "disk": disk,
            "procs": procs,
            "running": running,
            "threads": threads,
        }


# ---------------------------------------------------------------------------
# 进程树构建
# ---------------------------------------------------------------------------
def build_tree(procs, sort_key, reverse):
    by_pid = {p["pid"]: p for p in procs}
    children = {}
    roots = []
    for p in procs:
        if p["ppid"] in by_pid and p["ppid"] != p["pid"]:
            children.setdefault(p["ppid"], []).append(p)
        else:
            roots.append(p)

    def key_fn(p):
        if sort_key == "pid":
            return p["pid"]
        if sort_key == "mem":
            return p["rss"]
        if sort_key == "time":
            return p["time"]
        if sort_key == "user":
            return p["user"]
        return p["cpu"]

    out = []

    def walk(node, prefix, is_last, is_root):
        cp = dict(node)
        if is_root:
            cp["tree_prefix"] = ""
            next_prefix = ""
        else:
            cp["tree_prefix"] = prefix + ("└─" if is_last else "├─")
            next_prefix = prefix + ("  " if is_last else "│ ")
        out.append(cp)
        kids = sorted(children.get(node["pid"], []), key=key_fn, reverse=reverse)
        for idx, k in enumerate(kids):
            walk(k, next_prefix, idx == len(kids) - 1, False)

    roots.sort(key=key_fn, reverse=reverse)
    for r in roots:
        walk(r, "", True, True)
    return out


# ---------------------------------------------------------------------------
# curses 界面绘制
# ---------------------------------------------------------------------------
SORT_OPTIONS = [
    ("cpu", "CPU 占用%"),
    ("mem", "内存占用"),
    ("pid", "进程 PID"),
    ("time", "累计时间"),
    ("user", "所属用户"),
]

SIGNALS = [
    (signal.SIGTERM, "SIGTERM (15) - 正常终止"),
    (signal.SIGKILL, "SIGKILL (9)  - 强制杀死"),
    (signal.SIGHUP,  "SIGHUP  (1)  - 重载配置"),
    (signal.SIGINT,  "SIGINT  (2)  - 中断信号"),
    (signal.SIGSTOP, "SIGSTOP (19) - 暂停进程"),
    (signal.SIGCONT, "SIGCONT (18) - 恢复运行"),
]


class ZhMonApp:
    def __init__(self, stdscr, interval: float = 1.5):
        self.stdscr = stdscr
        self.mon = SysMonitor()
        self.interval = max(0.3, interval)
        self.sort_key = "cpu"
        self.sort_rev = True
        self.tree_mode = False
        self.show_kthreads = False
        self.paused = False
        self.filter_text = ""
        self.selected_idx = 0
        self.scroll_off = 0
        self.status_msg = ""
        self.status_expire = 0.0
        self.snap = None
        self.displayed = []
        self._init_colors()
        # 首次采样预热
        self.mon.snapshot()
        time.sleep(0.15)
        self.snap = self.mon.snapshot()

    def _init_colors(self):
        curses.start_color()
        curses.use_default_colors()
        curses.init_pair(1, curses.COLOR_GREEN, -1)    # 正常/用户CPU/已用内存
        curses.init_pair(2, curses.COLOR_RED, -1)      # 高负载/内核CPU
        curses.init_pair(3, curses.COLOR_CYAN, -1)     # 标签/IO/网络
        curses.init_pair(4, curses.COLOR_YELLOW, -1)   # 警告/缓存
        curses.init_pair(5, curses.COLOR_BLACK, curses.COLOR_CYAN)    # 表头
        curses.init_pair(6, curses.COLOR_BLACK, curses.COLOR_GREEN)   # 选中行
        curses.init_pair(7, curses.COLOR_WHITE, curses.COLOR_BLUE)    # 底部功能键/弹窗标题
        curses.init_pair(8, curses.COLOR_MAGENTA, -1)  # ZRAM / 树状

    def set_msg(self, msg: str, duration: float = 2.5):
        self.status_msg = msg
        self.status_expire = time.monotonic() + duration

    def safe_add(self, y: int, x: int, text: str, attr=0):
        max_y, max_x = self.stdscr.getmaxyx()
        if y < 0 or y >= max_y or x < 0 or x >= max_x:
            return
        avail = max_x - x - (1 if y == max_y - 1 else 0)
        if avail <= 0:
            return
        t = truncate_cjk(text, avail)
        try:
            self.stdscr.addstr(y, x, t, attr)
        except curses.error:
            pass

    def draw_bar(self, y: int, x: int, width: int, label: str, segments, right_text: str):
        """绘制 htop 风格彩色进度条，segments=[(ratio, color_pair), ...]"""
        label_w = display_width(label)
        right_w = display_width(right_text)
        bar_w = width - label_w - right_w - 4  # [ ... ] + 2 spaces
        self.safe_add(y, x, label, curses.color_pair(3) | curses.A_BOLD)
        bx = x + label_w
        if bar_w < 6:
            self.safe_add(y, bx + 1, right_text, curses.A_BOLD)
            return
        self.safe_add(y, bx, "[", curses.A_BOLD)
        used_cols = 0
        for ratio, cp in segments:
            cols = int(round(max(0.0, min(1.0, ratio)) * bar_w))
            if used_cols + cols > bar_w:
                cols = bar_w - used_cols
            if cols > 0:
                self.safe_add(y, bx + 1 + used_cols, "|" * cols, curses.color_pair(cp) | curses.A_BOLD)
                used_cols += cols
        if used_cols < bar_w:
            self.safe_add(y, bx + 1 + used_cols, " " * (bar_w - used_cols), curses.A_DIM)
        self.safe_add(y, bx + 1 + bar_w, "] ", curses.A_BOLD)
        self.safe_add(y, bx + 3 + bar_w, right_text, curses.A_BOLD)

    def draw_header(self, max_x: int) -> int:
        s = self.snap
        cpu = s["cpu"]
        mem = s["mem"]
        y = 0

        # 标题行
        title = f" zhmon 中文资源管理器 | {self.mon.hostname} | 内核 {self.mon.kernel} ({self.mon.arch})"
        state_tag = " [已暂停]" if self.paused else f" 刷新:{self.interval:.1f}s"
        self.safe_add(y, 0, pad_cjk(title, max_x - display_width(state_tag)) + state_tag, curses.color_pair(7) | curses.A_BOLD)
        y += 1

        half = max_x // 2
        left_w = half - 1
        right_x = half + 1
        right_w = max_x - right_x

        # CPU 分核条（最多显示 16 核以免占满小屏）
        core_keys = sorted([k for k in cpu if k != "cpu"], key=lambda k: int(k[3:]))
        if max_x >= 72 and len(core_keys) > 0:
            # 最多显示 8 行左右
            show_cores = core_keys[:16]
            per_row = 2 if len(show_cores) <= 8 else 4
            if per_row == 4 and max_x < 100:
                per_row = 2
            col_w = max(18, (max_x - (per_row - 1)) // per_row)
            rows = (len(show_cores) + per_row - 1) // per_row
            for r in range(min(rows, 4)):
                for c in range(per_row):
                    idx = r * per_row + c
                    if idx >= len(show_cores):
                        break
                    ck = show_cores[idx]
                    busy, u, sy, iow = cpu[ck]
                    lbl = f"{ck[3:]:>2}"
                    self.draw_bar(
                        y + r, c * (col_w + 1), col_w, lbl,
                        [(u / 100.0, 1), (sy / 100.0, 2), (iow / 100.0, 3)],
                        f"{busy:4.1f}%"
                    )
            y += min(rows, 4)
        else:
            busy, u, sy, iow = cpu.get("cpu", (0.0, 0.0, 0.0, 0.0))
            self.draw_bar(
                y, 0, max_x, "CPU ",
                [(u / 100.0, 1), (sy / 100.0, 2), (iow / 100.0, 3)],
                f"{busy:5.1f}%"
            )
            y += 1

        # 内存条（左）与系统摘要（右）
        mtot = max(1, mem["total"])
        mem_txt = f"{fmt_bytes(mem['used'])}/{fmt_bytes(mem['total'])}"
        self.draw_bar(
            y, 0, left_w if max_x >= 76 else max_x, "内存 ",
            [(mem["used"] / mtot, 1), (mem["buffers"] / mtot, 3), (mem["cached"] / mtot, 4)],
            mem_txt
        )
        if max_x >= 76:
            info_line1 = f"进程: {len(s['procs'])} 总 / {s['threads']} 线程 / {s['running']} 运行"
            self.safe_add(y, right_x, info_line1, curses.A_BOLD)
        y += 1

        # Swap / ZRAM 条（左）与负载/运行时间（右）
        z = mem.get("zram")
        stot = mem["swap_total"]
        if z:
            z_ratio = (z["orig"] / max(1, z["disk"]))
            sw_txt = f"{fmt_bytes(z['orig'])}/{fmt_bytes(z['disk'])} ({z['alg']} {z['ratio']:.1f}x)"
            sw_lbl = "ZRAM "
            sw_segs = [(z_ratio, 8)]
        elif stot > 0:
            sw_txt = f"{fmt_bytes(mem['swap_used'])}/{fmt_bytes(stot)}"
            sw_lbl = "交换 "
            sw_segs = [(mem["swap_used"] / stot, 2)]
        else:
            sw_txt = "未启用"
            sw_lbl = "交换 "
            sw_segs = []

        self.draw_bar(y, 0, left_w if max_x >= 76 else max_x, sw_lbl, sw_segs, sw_txt)
        if max_x >= 76:
            info_line2 = f"负载: {s['load']}  运行: {fmt_uptime(s['uptime'])}"
            self.safe_add(y, right_x, info_line2, curses.color_pair(3) | curses.A_BOLD)
        y += 1

        # 磁盘 + 实时网络速率
        d_used, d_tot, d_avail, d_pct = s["disk"]
        disk_txt = f"/ {fmt_bytes(d_used)}/{fmt_bytes(d_tot)} ({d_pct:.0f}%)"
        net_txt = f"网络 ↓{fmt_rate(s['rx'])} ↑{fmt_rate(s['tx'])}"
        self.safe_add(y, 0, disk_txt, curses.color_pair(4 if d_pct >= 80 else 1) | curses.A_BOLD)
        if max_x >= 76:
            self.safe_add(y, right_x, net_txt, curses.color_pair(3) | curses.A_BOLD)
        else:
            self.safe_add(y, display_width(disk_txt) + 2, net_txt, curses.color_pair(3) | curses.A_BOLD)
        y += 1

        return y

    def filter_and_sort(self):
        procs = list(self.snap["procs"])
        if not self.show_kthreads:
            procs = [p for p in procs if not p["kthread"]]
        if self.filter_text:
            kw = self.filter_text.lower()
            procs = [
                p for p in procs
                if kw in p["cmd"].lower() or kw in p["user"].lower() or kw in str(p["pid"])
            ]

        if self.tree_mode:
            self.displayed = build_tree(procs, self.sort_key, self.sort_rev)
        else:
            key_map = {
                "cpu": lambda p: p["cpu"],
                "mem": lambda p: p["rss"],
                "pid": lambda p: p["pid"],
                "time": lambda p: p["time"],
                "user": lambda p: p["user"],
            }
            procs.sort(key=key_map.get(self.sort_key, key_map["cpu"]), reverse=self.sort_rev)
            self.displayed = procs

        if self.displayed:
            self.selected_idx = max(0, min(self.selected_idx, len(self.displayed) - 1))
        else:
            self.selected_idx = 0
            self.scroll_off = 0

    def draw_table(self, start_y: int, max_y: int, max_x: int):
        # 过滤/状态提示行
        table_h = max_y - start_y - 2  # 表头1行 + 底栏1行
        if table_h < 2:
            return

        # 排序指示箭头
        arrow = "▼" if self.sort_rev else "▲"
        def hdr(label, key, w, align="left"):
            mark = f"{label}{arrow}" if self.sort_key == key else label
            return pad_cjk(mark, w, align)

        cols = (
            hdr("PID", "pid", 7, "right") + " " +
            hdr("用户", "user", 9, "left") + " " +
            pad_cjk("状态", 4, "center") + " " +
            hdr("CPU%", "cpu", 6, "right") + " " +
            hdr("内存%", "mem", 6, "right") + " " +
            pad_cjk("物理内存", 8, "right") + " " +
            pad_cjk("线程", 4, "right") + " " +
            hdr("时长", "time", 9, "right") + " " +
            "命令"
        )
        self.safe_add(start_y, 0, pad_cjk(cols, max_x), curses.color_pair(5) | curses.A_BOLD)

        # 调整滚动偏移
        if self.selected_idx < self.scroll_off:
            self.scroll_off = self.selected_idx
        elif self.selected_idx >= self.scroll_off + table_h:
            self.scroll_off = self.selected_idx - table_h + 1

        for row_i in range(table_h):
            idx = self.scroll_off + row_i
            y = start_y + 1 + row_i
            if idx >= len(self.displayed):
                break
            p = self.displayed[idx]
            st_zh = STATE_MAP.get(p["state"], p["state"])
            cmd = (p.get("tree_prefix", "") + p["cmd"]) if self.tree_mode else p["cmd"]
            line = (
                pad_cjk(str(p["pid"]), 7, "right") + " " +
                pad_cjk(p["user"], 9, "left") + " " +
                pad_cjk(st_zh, 4, "center") + " " +
                pad_cjk(f"{p['cpu']:.1f}", 6, "right") + " " +
                pad_cjk(f"{p['mem']:.1f}", 6, "right") + " " +
                pad_cjk(fmt_bytes(p["rss"]), 8, "right") + " " +
                pad_cjk(str(p["threads"]), 4, "right") + " " +
                pad_cjk(fmt_proc_time(p["time"]), 9, "right") + " " +
                cmd
            )
            if idx == self.selected_idx:
                attr = curses.color_pair(6) | curses.A_BOLD
            elif p["cpu"] >= 50.0:
                attr = curses.color_pair(2) | curses.A_BOLD
            elif p["state"] == "R":
                attr = curses.color_pair(1)
            elif p["kthread"]:
                attr = curses.A_DIM
            else:
                attr = 0
            self.safe_add(y, 0, pad_cjk(line, max_x), attr)

    def draw_footer(self, max_y: int, max_x: int):
        y = max_y - 1
        now = time.monotonic()
        if self.status_msg and now < self.status_expire:
            self.safe_add(y, 0, pad_cjk(f" 提示: {self.status_msg}", max_x), curses.color_pair(4) | curses.A_BOLD)
            return
        if self.filter_text:
            extra = f" [筛选: {self.filter_text} | Esc清除]"
        else:
            extra = f" [树状:{'开' if self.tree_mode else '关'} 内核线程:{'显' if self.show_kthreads else '隐'}]"
        keys = "F1帮助  F3搜索  F5树状  F6排序  F9终止  Enter详情  H内核  Space暂停  q退出"
        bar = pad_cjk(keys, max_x - display_width(extra)) + extra
        self.safe_add(y, 0, bar, curses.color_pair(7) | curses.A_BOLD)

    def show_popup(self, title: str, lines, wait_key=True):
        max_y, max_x = self.stdscr.getmaxyx()
        box_w = min(max_x - 4, max(44, max((display_width(ln) for ln in lines), default=20) + 6))
        box_h = min(max_y - 4, len(lines) + 4)
        top = max(0, (max_y - box_h) // 2)
        left = max(0, (max_x - box_w) // 2)

        win = curses.newwin(box_h, box_w, top, left)
        win.keypad(True)
        win.box()
        win.addstr(0, 2, truncate_cjk(f" {title} ", box_w - 4), curses.color_pair(7) | curses.A_BOLD)
        for i, ln in enumerate(lines[:box_h - 3]):
            try:
                win.addstr(1 + i, 2, truncate_cjk(ln, box_w - 4))
            except curses.error:
                pass
        hint = "按任意键关闭"
        try:
            win.addstr(box_h - 2, max(2, (box_w - display_width(hint)) // 2), hint, curses.color_pair(3) | curses.A_BOLD)
        except curses.error:
            pass
        win.refresh()
        if wait_key:
            self.stdscr.nodelay(False)
            win.getch()
            self.stdscr.nodelay(True)

    def prompt_filter(self):
        max_y, max_x = self.stdscr.getmaxyx()
        curses.echo()
        curses.curs_set(1)
        self.stdscr.nodelay(False)
        try:
            self.safe_add(max_y - 1, 0, pad_cjk(" 搜索关键字(PID/用户/命令，空字符串清除): ", max_x), curses.color_pair(7) | curses.A_BOLD)
            self.stdscr.move(max_y - 1, min(max_x - 2, 41))
            self.stdscr.refresh()
            raw = self.stdscr.getstr(max_y - 1, min(max_x - 2, 41), 40)
            self.filter_text = raw.decode("utf-8", errors="replace").strip()
            self.selected_idx = 0
            self.scroll_off = 0
        except Exception:
            pass
        finally:
            curses.noecho()
            curses.curs_set(0)
            self.stdscr.nodelay(True)

    def popup_menu(self, title: str, items):
        max_y, max_x = self.stdscr.getmaxyx()
        box_w = min(max_x - 4, max(36, max(display_width(x) for x in items) + 8))
        box_h = min(max_y - 4, len(items) + 4)
        top = max(0, (max_y - box_h) // 2)
        left = max(0, (max_x - box_w) // 2)
        win = curses.newwin(box_h, box_w, top, left)
        win.keypad(True)
        cur = 0
        self.stdscr.nodelay(False)
        try:
            while True:
                win.erase()
                win.box()
                win.addstr(0, 2, truncate_cjk(f" {title} ", box_w - 4), curses.color_pair(7) | curses.A_BOLD)
                for i, it in enumerate(items[:box_h - 3]):
                    attr = (curses.color_pair(6) | curses.A_BOLD) if i == cur else 0
                    try:
                        win.addstr(1 + i, 2, pad_cjk(f" {it}", box_w - 4), attr)
                    except curses.error:
                        pass
                win.refresh()
                ch = win.getch()
                if ch in (curses.KEY_UP, ord("k")):
                    cur = (cur - 1) % len(items)
                elif ch in (curses.KEY_DOWN, ord("j")):
                    cur = (cur + 1) % len(items)
                elif ch in (10, 13, curses.KEY_ENTER):
                    return cur
                elif ch in (27, ord("q"), ord("Q")):
                    return None
        finally:
            self.stdscr.nodelay(True)

    def action_kill(self):
        if not self.displayed:
            return
        p = self.displayed[self.selected_idx]
        idx = self.popup_menu(f"发送信号给 PID {p['pid']} ({p['comm']})", [s[1] for s in SIGNALS])
        if idx is None:
            return
        sig, label = SIGNALS[idx]
        try:
            os.kill(p["pid"], sig)
            self.set_msg(f"已向 PID {p['pid']} 发送 {label.split()[0]}")
        except PermissionError:
            self.set_msg(f"权限不足：无法向 PID {p['pid']} 发送信号（请用 sudo 运行）", 4.0)
        except ProcessLookupError:
            self.set_msg(f"进程 PID {p['pid']} 已退出")
        except OSError as e:
            self.set_msg(f"发送失败: {e}", 4.0)

    def action_sort(self):
        idx = self.popup_menu("选择排序字段（Enter 确认）", [s[1] for s in SORT_OPTIONS])
        if idx is None:
            return
        new_key = SORT_OPTIONS[idx][0]
        if new_key == self.sort_key:
            self.sort_rev = not self.sort_rev
        else:
            self.sort_key = new_key
            self.sort_rev = (new_key != "pid" and new_key != "user")
        self.set_msg(f"已按 {SORT_OPTIONS[idx][1]} {'降序' if self.sort_rev else '升序'} 排列")

    def action_help(self):
        self.show_popup("zhmon 中文快捷键帮助", [
            "↑ / ↓               上下移动选中进程",
            "PgUp / PgDn         翻页浏览进程列表",
            "Home / End          跳至顶部 / 底部",
            "Enter 或 i          查看选中进程详细信息",
            "/  或 F3            搜索过滤（PID/用户/命令）",
            "Esc                 清除当前搜索过滤",
            "F5 或 T             切换进程树状视图",
            "F6 或 s             打开排序菜单（C/M/P快捷切换）",
            "r                   切换升序 / 降序",
            "F9 或 k             向选中进程发送信号（终止/暂停）",
            "H                   显示 / 隐藏内核线程",
            "Space               暂停 / 恢复自动刷新",
            "+ / -               加快 / 减慢刷新频率",
            "q / F10             退出 zhmon",
        ])

    def run(self):
        curses.curs_set(0)
        self.stdscr.keypad(True)
        self.stdscr.nodelay(True)
        last_refresh = time.monotonic()

        while True:
            now = time.monotonic()
            if not self.paused and (now - last_refresh >= self.interval):
                self.snap = self.mon.snapshot()
                last_refresh = now

            self.filter_and_sort()
            max_y, max_x = self.stdscr.getmaxyx()
            self.stdscr.erase()
            if max_y < 10 or max_x < 40:
                self.safe_add(0, 0, "终端窗口过小，请放大窗口（至少 40x10）。")
            else:
                hdr_end = self.draw_header(max_x)
                self.draw_table(hdr_end, max_y, max_x)
                self.draw_footer(max_y, max_x)
            self.stdscr.refresh()

            ch = self.stdscr.getch()
            if ch == -1:
                time.sleep(0.05)
                continue

            table_h = max(1, max_y - 10)
            if ch in (ord("q"), ord("Q"), curses.KEY_F10):
                break
            elif ch == curses.KEY_UP:
                self.selected_idx = max(0, self.selected_idx - 1)
            elif ch == curses.KEY_DOWN:
                self.selected_idx = min(max(0, len(self.displayed) - 1), self.selected_idx + 1)
            elif ch == curses.KEY_PPAGE:
                self.selected_idx = max(0, self.selected_idx - table_h)
            elif ch == curses.KEY_NPAGE:
                self.selected_idx = min(max(0, len(self.displayed) - 1), self.selected_idx + table_h)
            elif ch == curses.KEY_HOME:
                self.selected_idx = 0
            elif ch == curses.KEY_END:
                self.selected_idx = max(0, len(self.displayed) - 1)
            elif ch in (10, 13, curses.KEY_ENTER, ord("i")):
                if self.displayed:
                    p = self.displayed[self.selected_idx]
                    self.show_popup(f"进程详情 - PID {p['pid']}", self.mon.read_proc_detail(p["pid"]))
            elif ch in (ord("/"), curses.KEY_F3):
                self.prompt_filter()
            elif ch == 27:  # Esc
                if self.filter_text:
                    self.filter_text = ""
                    self.set_msg("已清除筛选")
            elif ch in (curses.KEY_F5, ord("T"), ord("t")):
                self.tree_mode = not self.tree_mode
                self.set_msg(f"树状视图: {'开启' if self.tree_mode else '关闭'}")
            elif ch in (curses.KEY_F6, ord("s"), ord("S")):
                self.action_sort()
            elif ch == ord("r"):
                self.sort_rev = not self.sort_rev
            elif ch == ord("C"):
                self.sort_key, self.sort_rev = "cpu", True
            elif ch == ord("M"):
                self.sort_key, self.sort_rev = "mem", True
            elif ch == ord("P"):
                self.sort_key, self.sort_rev = "pid", False
            elif ch in (curses.KEY_F9, ord("k")):
                self.action_kill()
            elif ch in (ord("H"),):
                self.show_kthreads = not self.show_kthreads
                self.set_msg(f"内核线程: {'显示' if self.show_kthreads else '隐藏'}")
            elif ch == ord(" "):
                self.paused = not self.paused
                self.set_msg("已暂停刷新" if self.paused else "已恢复刷新")
            elif ch in (ord("+"), ord("=")):
                self.interval = max(0.3, round(self.interval - 0.3, 1))
                self.set_msg(f"刷新间隔调整为 {self.interval:.1f}s")
            elif ch in (ord("-"), ord("_")):
                self.interval = min(10.0, round(self.interval + 0.5, 1))
                self.set_msg(f"刷新间隔调整为 {self.interval:.1f}s")
            elif ch in (curses.KEY_F1, ord("h"), ord("?")):
                self.action_help()


def print_once(top_n: int = 12):
    """非交互快照模式（适合管道、脚本巡检与环境验证）"""
    mon = SysMonitor()
    mon.snapshot()
    time.sleep(0.25)
    s = mon.snapshot()
    cpu_all = s["cpu"].get("cpu", (0.0, 0.0, 0.0, 0.0))
    mem = s["mem"]
    z = mem.get("zram")
    d_used, d_tot, _, d_pct = s["disk"]

    print(f"=== zhmon 系统快照 | {mon.hostname} | 内核 {mon.kernel} ({mon.arch}) ===")
    print(f"CPU总览: {cpu_all[0]:.1f}% (用户 {cpu_all[1]:.1f}% / 系统 {cpu_all[2]:.1f}% / IO等待 {cpu_all[3]:.1f}%)")
    print(f"内存占用: {fmt_bytes(mem['used'])} / {fmt_bytes(mem['total'])}  (可用 {fmt_bytes(mem['avail'])})")
    if z:
        print(f"ZRAM状态: {fmt_bytes(z['orig'])} / {fmt_bytes(z['disk'])}  算法={z['alg']}  压缩比={z['ratio']:.2f}x  实际物理占用={fmt_bytes(z['mem_used'])}")
    else:
        print(f"交换分区: {fmt_bytes(mem['swap_used'])} / {fmt_bytes(mem['swap_total'])}")
    print(f"根分区 / : {fmt_bytes(d_used)} / {fmt_bytes(d_tot)} ({d_pct:.1f}%)  网络: ↓{fmt_rate(s['rx'])} ↑{fmt_rate(s['tx'])}")
    print(f"负载: {s['load']}  运行时间: {fmt_uptime(s['uptime'])}  进程/线程: {len(s['procs'])} / {s['threads']}")
    print()
    print(f"{'PID':>7} {'用户':<10} {'状态':<4} {'CPU%':>6} {'内存%':>6} {'物理内存':>8}  命令")
    procs = [p for p in s["procs"] if not p["kthread"]]
    procs.sort(key=lambda p: (p["cpu"], p["rss"]), reverse=True)
    for p in procs[:top_n]:
        st = STATE_MAP.get(p["state"], p["state"])
        print(
            f"{p['pid']:>7} {pad_cjk(p['user'], 10)} {pad_cjk(st, 4)} "
            f"{p['cpu']:>6.1f} {p['mem']:>6.1f} {fmt_bytes(p['rss']):>8}  {truncate_cjk(p['cmd'], 70)}"
        )


def main():
    parser = argparse.ArgumentParser(description="zhmon - 中文终端系统资源管理器（参考 htop）")
    parser.add_argument("-d", "--delay", type=float, default=1.5, help="刷新间隔（秒，默认 1.5）")
    parser.add_argument("--once", action="store_true", help="输出一次中文系统快照后退出（非交互）")
    parser.add_argument("-n", "--top", type=int, default=12, help="--once 模式下显示的进程数量")
    args = parser.parse_args()

    if args.once or not sys.stdout.isatty():
        print_once(args.top)
        return

    try:
        curses.wrapper(lambda stdscr: ZhMonApp(stdscr, interval=args.delay).run())
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
