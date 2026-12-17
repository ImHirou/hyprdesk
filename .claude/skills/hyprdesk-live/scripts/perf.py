#!/usr/bin/env python3
"""Sample iGPU load (RC6 residency) and per-process CPU/RSS over a short window.

Usage: perf.py [seconds=5] [extra process names...]

Tracks Hyprland, Quickshell, kitty, mpv/mpvpaper and common scene programs by
default, plus every process whose command line mentions "hyprdesk".
GPU busy % = 100 - share of the window the GPU spent in RC6 (idle).
Per process: GPU render and video (decode) engine time from DRM fdinfo, as % of the
window. Unlike RC6 this is not blurred by other programs (Quickshell, cava).
"""
import glob
import os
import sys
import time

DEFAULT_NAMES = {
    "Hyprland", "qs", "quickshell", "kitty", "mpv", "mpvpaper",
    "cmatrix", "cbonsai", "cava", "chafa", "btop",
}


def read_text(path):
    try:
        with open(path, "rb") as f:
            return f.read().decode(errors="replace")
    except OSError:
        return None


def read_int(path):
    text = read_text(path)
    try:
        return int(text.strip()) if text is not None else None
    except ValueError:
        return None


def gpu_paths():
    for rc6 in sorted(glob.glob("/sys/class/drm/card*/power/rc6_residency_ms")):
        card = os.path.dirname(os.path.dirname(rc6))
        return rc6, os.path.join(card, "gt_act_freq_mhz")
    return None, None


def tracked_processes(names):
    found = {}
    me = {str(os.getpid()), str(os.getppid())}  # this script and the shell that ran it
    for pid in os.listdir("/proc"):
        if not pid.isdigit() or pid in me:
            continue
        comm = read_text(f"/proc/{pid}/comm")
        cmd = read_text(f"/proc/{pid}/cmdline")
        if comm is None or cmd is None:
            continue
        comm = comm.strip()
        cmd = cmd.replace("\0", " ").strip()
        if comm in names or "hyprdesk" in cmd:
            found[pid] = (comm, cmd)
    return found


def cpu_ticks(pid):
    stat = read_text(f"/proc/{pid}/stat")
    if stat is None:
        return None
    fields = stat.rsplit(")", 1)[1].split()
    return int(fields[11]) + int(fields[12])  # utime + stime


def gpu_ns(pid):
    """Engine busy time (ns) of a process over all its DRM clients: {"render": n, "video": n}."""
    clients = {}
    try:
        fds = os.listdir(f"/proc/{pid}/fdinfo")
    except OSError:
        return {}
    for fd in fds:
        text = read_text(f"/proc/{pid}/fdinfo/{fd}")
        if not text or "drm-client-id" not in text:
            continue
        cid, eng = None, {}
        for line in text.splitlines():
            key, _, value = line.partition(":")
            if key == "drm-client-id":
                cid = value.strip()
            elif key.startswith("drm-engine-") and value.strip().endswith("ns"):
                eng[key[len("drm-engine-"):]] = int(value.split()[0])
        if cid:
            clients[cid] = eng  # several fds of one client report the same counters
    total = {}
    for eng in clients.values():
        for k, v in eng.items():
            total[k] = total.get(k, 0) + v
    return total


def rss_mb(pid):
    status = read_text(f"/proc/{pid}/status") or ""
    for line in status.splitlines():
        if line.startswith("VmRSS:"):
            return int(line.split()[1]) / 1024
    return 0.0


def main():
    seconds = float(sys.argv[1]) if len(sys.argv) > 1 else 5.0
    names = DEFAULT_NAMES | set(sys.argv[2:])
    hz = os.sysconf("SC_CLK_TCK")
    rc6_path, freq_path = gpu_paths()

    procs = tracked_processes(names)
    t0 = time.monotonic()
    rc6_0 = read_int(rc6_path) if rc6_path else None
    ticks_0 = {pid: cpu_ticks(pid) for pid in procs}
    gpu_0 = {pid: gpu_ns(pid) for pid in procs}

    freqs = []
    while time.monotonic() - t0 < seconds:
        time.sleep(0.5)
        if freq_path:
            freq = read_int(freq_path)
            if freq is not None:
                freqs.append(freq)

    elapsed = time.monotonic() - t0
    rc6_1 = read_int(rc6_path) if rc6_path else None

    if rc6_0 is not None and rc6_1 is not None:
        idle = 100.0 * (rc6_1 - rc6_0) / (elapsed * 1000.0)
        print(f"GPU busy ~{100.0 - idle:.0f}% (RC6 idle {idle:.0f}%) over {elapsed:.1f}s; "
              f"act freq MHz min/avg/max: {min(freqs)}/{sum(freqs) // len(freqs)}/{max(freqs)}"
              if freqs else f"GPU busy ~{100.0 - idle:.0f}% over {elapsed:.1f}s")
    else:
        print("GPU: RC6 counter not found")

    rows = []
    for pid, (comm, cmd) in procs.items():
        before, after = ticks_0.get(pid), cpu_ticks(pid)
        if before is None or after is None:
            continue
        cpu = 100.0 * (after - before) / hz / elapsed
        g0, g1 = gpu_0.get(pid, {}), gpu_ns(pid)
        gpu = {k: 100.0 * (g1.get(k, 0) - g0.get(k, 0)) / (elapsed * 1e9) for k in ("render", "video")}
        rows.append((cpu, pid, comm, rss_mb(pid), cmd, gpu))

    rows.sort(key=lambda r: r[0] + r[5]["render"] + r[5]["video"], reverse=True)
    print(f"{'CPU%':>6} {'GPU3D%':>6} {'VIDEO%':>6} {'RSS MB':>7} {'PID':>7}  COMM / CMD")
    total_cpu = total_rss = 0.0
    for cpu, pid, comm, rss, cmd, gpu in rows:
        print(f"{cpu:6.1f} {gpu['render']:6.1f} {gpu['video']:6.1f} {rss:7.0f} {pid:>7}  {comm}  {cmd[:80]}")
        if "hyprdesk" in cmd:
            total_cpu += cpu
            total_rss += rss
    print(f"hyprdesk-tagged processes: CPU {total_cpu:.1f}%, RSS {total_rss:.0f} MB "
          "(programs inside kitty are not tagged; read their PIDs from pid files)")


if __name__ == "__main__":
    main()
