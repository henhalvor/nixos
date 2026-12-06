"""Long-running power sampler for Intel laptops (written for galaxy-book6-pro).

Every INTERVAL seconds it appends one CSV row to
/var/lib/power-logger/<YYYY-MM-DD>.csv with the battery draw and the
things that explain it: package/core/uncore power (RAPL), CPU load per
core type, package C10 / S0ix residency, GPU engine busy, display state,
focused window, top processes, device runtime-PM state, network and disk.

Rates and percentages are averages over the interval just ended. The first
row after start (and after a suspend) is the baseline and has empty deltas.
Needs root: RAPL energy and other users' /proc/<pid>/fdinfo.
"""

import csv
import glob
import json
import os
import socket
import sys
import time
from datetime import datetime

INTERVAL = int(os.environ.get("POWER_LOGGER_INTERVAL", "30"))
OUT_DIR = os.environ.get("STATE_DIRECTORY", "/var/lib/power-logger")
CLK_TCK = os.sysconf("SC_CLK_TCK")
NCPU = os.cpu_count() or 1

FIELDS = [
    "time", "interval_s", "suspended_s",
    # power source
    "ac_online", "bat_status", "bat_pct", "bat_mw",
    # SoC power (RAPL, averaged over the interval)
    "pkg_w", "core_w", "uncore_w", "dram_w",
    # policy
    "platform_profile", "epp", "pkg_temp_c",
    # CPU
    "cpu_busy_pct", "pcore_busy_pct", "ecore_busy_pct", "lpe_busy_pct",
    "avg_mhz", "irq_per_s", "ctxsw_per_s",
    # deep idle (runtime): PC10 and S0ix (SLP_S0) residency
    "pc10_pct", "s0ix_pct",
    # GPU
    "gt0_rc6_pct", "gt1_rc6_pct", "gt0_mhz", "gt1_mhz",
    "gpu_rcs_pct", "gpu_vcs_pct", "gpu_vecs_pct", "gpu_bcs_pct", "gpu_ccs_pct",
    "gpu_top_client",
    # display
    "panel_enabled", "dpms", "brightness_pct", "refresh_hz", "vrr", "lid",
    "focused_app", "focused_fullscreen", "focused_title",
    # I/O
    "wifi_rx_kbps", "wifi_tx_kbps", "disk_r_kbps", "disk_w_kbps",
    # devices kept awake (runtime PM active, power/control=on)
    "pci_active", "usb_active",
    # who used the CPU
    "top_procs", "logger_cpu_pct",
]

# ── small helpers ─────────────────────────────────────────────────────────


def rd(path, default=None):
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return default


def rd_int(path, default=None):
    v = rd(path)
    try:
        return int(v)
    except (TypeError, ValueError):
        return default


def first(pattern):
    m = sorted(glob.glob(pattern))
    return m[0] if m else None


def pct(part, whole):
    return round(100.0 * part / whole, 1) if whole else ""


# ── static discovery ──────────────────────────────────────────────────────

BAT = first("/sys/class/power_supply/BAT*")
ADP = next((p for p in glob.glob("/sys/class/power_supply/*")
            if rd(p + "/type") == "Mains"), None)
BACKLIGHT = first("/sys/class/backlight/*")
EDP = first("/sys/class/drm/card*-eDP-*")
LID = first("/proc/acpi/button/lid/*/state")
WIFI = next((n for n in os.listdir("/sys/class/net")
             if os.path.isdir(f"/sys/class/net/{n}/wireless")), None)
DISK = next((d for d in ("nvme0n1", "sda") if os.path.exists(f"/sys/block/{d}")), None)
PKG_TEMP = next((z for z in glob.glob("/sys/class/thermal/thermal_zone*")
                 if rd(z + "/type") == "x86_pkg_temp"), None)
GTS = sorted(glob.glob("/sys/class/drm/card*/device/tile*/gt*"))

RAPL = {}  # column -> (energy_uj path, wrap-around range)
for z in glob.glob("/sys/class/powercap/intel-rapl:0*"):
    name = rd(z + "/name")
    col = {"package-0": "pkg_w", "core": "core_w", "uncore": "uncore_w",
           "dram": "dram_w"}.get(name)
    if col and os.path.exists(z + "/energy_uj"):
        RAPL[col] = (z + "/energy_uj", rd_int(z + "/max_energy_range_uj", 2**32))

# Core types by cpu_capacity: highest = P, lowest = LP-E, between = E.
CAP = {}
for c in glob.glob("/sys/devices/system/cpu/cpu[0-9]*"):
    cap = rd_int(c + "/cpu_capacity")
    if cap is not None:
        CAP[int(c.rsplit("cpu", 1)[1])] = cap
caps = sorted(set(CAP.values()))
CORE_TYPE = {}
for cpu, cap in CAP.items():
    if len(caps) < 2:
        CORE_TYPE[cpu] = "p"
    elif cap >= caps[-2] and cap >= 0.95 * caps[-1]:
        CORE_TYPE[cpu] = "p"
    elif cap == caps[0]:
        CORE_TYPE[cpu] = "lpe"
    else:
        CORE_TYPE[cpu] = "e"


# ── samplers (raw counters; deltas computed later) ────────────────────────


def cpu_times():
    """{'all'|cpuN: (busy, total)} jiffies, plus interrupts and ctxsw."""
    out, intr, ctxt = {}, 0, 0
    with open("/proc/stat") as f:
        for line in f:
            p = line.split()
            if p[0].startswith("cpu"):
                v = list(map(int, p[1:9]))
                idle = v[3] + v[4]
                out[p[0]] = (sum(v) - idle, sum(v))
            elif p[0] == "intr":
                intr = int(p[1])
            elif p[0] == "ctxt":
                ctxt = int(p[1])
    return out, intr, ctxt


def proc_times():
    """{pid: (comm, utime+stime)} for every process."""
    out = {}
    for pid in os.listdir("/proc"):
        if not pid.isdigit():
            continue
        try:
            with open(f"/proc/{pid}/stat") as f:
                s = f.read()
        except OSError:
            continue
        r = s.rfind(")")
        comm = s[s.find("(") + 1:r]
        rest = s[r + 2:].split()
        out[int(pid)] = (comm, int(rest[11]) + int(rest[12]))
    return out


def gpu_clients():
    """{client_id: (comm, {engine: cycles}, total_cycles)} from DRM fdinfo."""
    out = {}
    for pid in os.listdir("/proc"):
        if not pid.isdigit():
            continue
        fddir = f"/proc/{pid}/fd"
        try:
            fds = os.listdir(fddir)
        except OSError:
            continue
        for fd in fds:
            try:
                if not os.readlink(f"{fddir}/{fd}").startswith("/dev/dri/"):
                    continue
                with open(f"/proc/{pid}/fdinfo/{fd}") as f:
                    info = f.read()
            except OSError:
                continue
            kv = dict(l.split(":", 1) for l in info.splitlines() if ":" in l)
            cid = kv.get("drm-client-id", "").strip()
            if not cid or cid in out:
                continue
            cycles, total = {}, 0
            for k, v in kv.items():
                if k.startswith("drm-cycles-"):
                    cycles[k[11:]] = int(v.split()[0])
                elif k.startswith("drm-total-cycles-"):
                    total = max(total, int(v.split()[0]))
            if cycles:
                out[cid] = (rd(f"/proc/{pid}/comm", "?"), cycles, total)
    return out


def idle_residency():
    base = "/sys/devices/system/cpu/cpuidle/low_power_idle_"
    return (rd_int(base + "cpu_residency_us", 0), rd_int(base + "system_residency_us", 0))


def gt_state():
    out = []
    for gt in GTS:
        out.append((rd_int(gt + "/gtidle/idle_residency_ms", 0),
                    rd_int(gt + "/freq0/act_freq", "")))
    return out


def net_bytes():
    if not WIFI:
        return 0, 0
    b = f"/sys/class/net/{WIFI}/statistics/"
    return rd_int(b + "rx_bytes", 0), rd_int(b + "tx_bytes", 0)


def disk_sectors():
    if not DISK:
        return 0, 0
    v = (rd(f"/sys/block/{DISK}/stat") or "").split()
    return (int(v[2]), int(v[6])) if len(v) > 6 else (0, 0)


def rapl_energy():
    return {col: rd_int(path, 0) for col, (path, _) in RAPL.items()}


def niri(request):
    """One request over niri's IPC socket; None if niri isn't running."""
    sock_path = first("/run/user/*/niri.*.sock")
    if not sock_path:
        return None
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.settimeout(2)
            s.connect(sock_path)
            s.sendall(json.dumps(request).encode() + b"\n")
            buf = b""
            while not buf.endswith(b"\n"):
                chunk = s.recv(65536)
                if not chunk:
                    break
                buf += chunk
        reply = json.loads(buf)
        return reply.get("Ok", {}).get(request)
    except (OSError, ValueError):
        return None


def runtime_active(pattern):
    """Short names of devices whose runtime PM is active."""
    names = []
    for d in sorted(glob.glob(pattern)):
        if rd(d + "/power/runtime_status") == "active":
            n = os.path.basename(d)
            names.append(n[8:] if n.startswith("0000:00:") else n)
    return " ".join(names)


def snapshot():
    cpu, intr, ctxt = cpu_times()
    return {
        "mono": time.monotonic(),
        "boot": time.clock_gettime(time.CLOCK_BOOTTIME),
        "cpu": cpu, "intr": intr, "ctxt": ctxt,
        "procs": proc_times(),
        "gpu": gpu_clients(),
        "idle": idle_residency(),
        "gt": gt_state(),
        "net": net_bytes(),
        "disk": disk_sectors(),
        "rapl": rapl_energy(),
        "self": sum(os.times()[:4]),
    }


# ── one row from two snapshots ────────────────────────────────────────────


def row(a, b):
    dt = b["mono"] - a["mono"]
    suspended = (b["boot"] - b["mono"]) - (a["boot"] - a["mono"])
    r = {"time": datetime.now().isoformat(timespec="seconds"),
         "interval_s": round(dt, 1), "suspended_s": round(suspended, 1)}

    # Power source
    r["ac_online"] = rd(ADP + "/online", "") if ADP else ""
    if BAT:
        r["bat_status"] = rd(BAT + "/status", "")
        r["bat_pct"] = rd(BAT + "/capacity", "")
        pw = rd_int(BAT + "/power_now")
        if pw is None:
            i, v = rd_int(BAT + "/current_now"), rd_int(BAT + "/voltage_now")
            pw = i * v // 1_000_000 if i is not None and v is not None else None
        r["bat_mw"] = pw // 1000 if pw is not None else ""

    # Anything below is meaningless across a suspend.
    if suspended > 5:
        return r

    for col, (_, wrap) in RAPL.items():
        d = b["rapl"][col] - a["rapl"][col]
        if d < 0:
            d += wrap
        r[col] = round(d / dt / 1e6, 2)

    r["platform_profile"] = rd("/sys/firmware/acpi/platform_profile", "")
    r["epp"] = rd("/sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference", "")
    t = rd_int(PKG_TEMP + "/temp") if PKG_TEMP else None
    r["pkg_temp_c"] = round(t / 1000, 1) if t is not None else ""

    # CPU busy per core type
    def busy(keys):
        db = sum(b["cpu"][k][0] - a["cpu"][k][0] for k in keys if k in a["cpu"])
        dtot = sum(b["cpu"][k][1] - a["cpu"][k][1] for k in keys if k in a["cpu"])
        return pct(db, dtot)

    r["cpu_busy_pct"] = busy(["cpu"])
    for t_, col in (("p", "pcore_busy_pct"), ("e", "ecore_busy_pct"), ("lpe", "lpe_busy_pct")):
        r[col] = busy([f"cpu{c}" for c, ty in CORE_TYPE.items() if ty == t_])
    freqs = [rd_int(f) for f in glob.glob("/sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_cur_freq")]
    freqs = [f for f in freqs if f]
    r["avg_mhz"] = round(sum(freqs) / len(freqs) / 1000) if freqs else ""
    r["irq_per_s"] = round((b["intr"] - a["intr"]) / dt)
    r["ctxsw_per_s"] = round((b["ctxt"] - a["ctxt"]) / dt)

    r["pc10_pct"] = pct((b["idle"][0] - a["idle"][0]) / 1e6, dt)
    r["s0ix_pct"] = pct((b["idle"][1] - a["idle"][1]) / 1e6, dt)

    # GPU
    for i, ((rc6a, _), (rc6b, mhz)) in enumerate(zip(a["gt"], b["gt"])):
        if i < 2:
            r[f"gt{i}_rc6_pct"] = pct((rc6b - rc6a) / 1000, dt)
            r[f"gt{i}_mhz"] = mhz
    eng_busy, client_busy = {}, {}
    for cid, (comm, cyc_b, tot_b) in b["gpu"].items():
        if cid not in a["gpu"]:
            continue
        _, cyc_a, tot_a = a["gpu"][cid]
        dtot = tot_b - tot_a
        if dtot <= 0:
            continue
        for eng, cb in cyc_b.items():
            share = (cb - cyc_a.get(eng, cb)) / dtot
            eng_busy[eng] = eng_busy.get(eng, 0) + share
            client_busy[comm] = client_busy.get(comm, 0) + share
    for eng in ("rcs", "vcs", "vecs", "bcs", "ccs"):
        r[f"gpu_{eng}_pct"] = round(min(eng_busy.get(eng, 0), 1) * 100, 1)
    if client_busy:
        comm, share = max(client_busy.items(), key=lambda kv: kv[1])
        r["gpu_top_client"] = f"{comm}:{round(share * 100, 1)}" if share > 0.001 else ""

    # Display
    r["panel_enabled"] = rd(EDP + "/enabled", "") if EDP else ""
    r["dpms"] = rd(EDP + "/dpms", "") if EDP else ""
    if BACKLIGHT:
        r["brightness_pct"] = pct(rd_int(BACKLIGHT + "/brightness", 0),
                                  rd_int(BACKLIGHT + "/max_brightness", 0))
    r["lid"] = (rd(LID, "") or "").split()[-1] if LID else ""
    outputs = niri("Outputs") or {}
    edp = next((o for n, o in outputs.items() if n.startswith("eDP")), None)
    logical = None
    if edp and edp.get("current_mode") is not None:
        mode = edp["modes"][edp["current_mode"]]
        r["refresh_hz"] = round(mode["refresh_rate"] / 1000, 1)
        r["vrr"] = int(bool(edp.get("vrr_enabled")))
        lg = edp.get("logical") or {}
        logical = (round(lg.get("width", 0)), round(lg.get("height", 0)))
    win = niri("FocusedWindow")
    if win:
        r["focused_app"] = win.get("app_id") or ""
        r["focused_title"] = (win.get("title") or "")[:80]
        size = (win.get("layout") or {}).get("window_size")
        r["focused_fullscreen"] = int(bool(size and logical and tuple(size) == logical))

    # I/O
    r["wifi_rx_kbps"] = round((b["net"][0] - a["net"][0]) * 8 / 1000 / dt, 1)
    r["wifi_tx_kbps"] = round((b["net"][1] - a["net"][1]) * 8 / 1000 / dt, 1)
    r["disk_r_kbps"] = round((b["disk"][0] - a["disk"][0]) * 512 / 1000 / dt, 1)
    r["disk_w_kbps"] = round((b["disk"][1] - a["disk"][1]) * 512 / 1000 / dt, 1)

    r["pci_active"] = runtime_active("/sys/bus/pci/devices/*")
    r["usb_active"] = runtime_active("/sys/bus/usb/devices/[0-9]*-[0-9]*")

    # Top 5 processes by CPU (% of one core), summed by command name
    by_comm = {}
    for pid, (comm, tb) in b["procs"].items():
        ta = a["procs"].get(pid)
        d = tb - (ta[1] if ta and ta[0] == comm else tb)
        if d > 0:
            by_comm[comm] = by_comm.get(comm, 0) + d
    top = sorted(by_comm.items(), key=lambda kv: -kv[1])[:5]
    r["top_procs"] = " ".join(f"{c.replace(' ', '_')}:{round(100 * j / CLK_TCK / dt, 1)}" for c, j in top)
    r["logger_cpu_pct"] = round(100 * (b["self"] - a["self"]) / dt, 2)
    return r


def main():
    os.makedirs(OUT_DIR, exist_ok=True)
    prev = snapshot()
    while True:
        # Sleep to the next wall-clock multiple of INTERVAL (aligned rows).
        time.sleep(INTERVAL - time.time() % INTERVAL)
        cur = snapshot()
        try:
            r = row(prev, cur)
        except Exception as e:  # never die on one bad sample
            print(f"sample failed: {e!r}", file=sys.stderr)
            prev = cur
            continue
        prev = cur
        path = os.path.join(OUT_DIR, datetime.now().strftime("%Y-%m-%d") + ".csv")
        new = not os.path.exists(path)
        with open(path, "a", newline="") as f:
            w = csv.DictWriter(f, fieldnames=FIELDS, extrasaction="ignore")
            if new:
                w.writeheader()
            w.writerow(r)


if __name__ == "__main__":
    main()
