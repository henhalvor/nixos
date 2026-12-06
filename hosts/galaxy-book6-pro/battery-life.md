# Battery life investigation

Why `galaxy-book6-pro` uses more power on Linux than on Windows, and what to
change. Status: **analysed, nothing changed yet**. The first 3½ days of
`power-logger` data are analysed in
[battery-life-analysis.md](battery-life-analysis.md). `power-logger` is
still collecting.

Started: 2026-12-02 (kernel 7.3.5, NixOS 25.11, Zen 1.24.3b, niri 25.11)

## The gap

| | Linux (now) | Windows (claimed) |
|---|---|---|
| Battery | ~4.35 Ah full charge ≈ 67–70 Wh (health ~103%) | same |
| Light use / video | 4.5–5.5 W for video in Zen | 20+ h ≈ **3.3–3.5 W** average |
| Idle, screen on | ~1.9 W (README baseline) | — |

Idle is already competitive. Video playback and general light use are 30–50%
above what Windows needs, which costs roughly 5–7 hours.

Windows battery figures are usually measured as local video playback at about
150 nits, Wi-Fi on, everything else idle. Compare like with like.

## Findings so far (2026-12-02, one-off readings)

- **Devices kept awake.** Runtime power management is off (`power/control=on`)
  for many PCI devices, so they never power down:
  - NVMe SSD (`01:00.0`)
  - Wi-Fi (`14.3`)
  - integrated sensor hub (`12.0`)
  - `0a.0`, `13.0`, `14.2`, `14.7`, `18.0`, `1f.0`, `1f.5`
- **The fingerprint reader keeps a USB controller awake.** The Goodix reader
  (`3-7`) is also `on`, which keeps `usb3` and the xHCI controller (`14.0`)
  active. The chip can only reach its deepest idle states when every device is
  idle.
- **Deep idle is rare in use.** During light use, PC10 (package deep idle) was
  ~15% of the time and runtime S0ix 0%.
- **Busy background.** About 3,500 interrupts/s and 6,000 context switches/s
  while lightly used. Background processes during the readings:
  - an `electron-forge` dev server (`kalk`) at ~65% CPU, plus esbuild and an
    Electron renderer
  - Claude, and T3 Code (Electron)
- **PCIe ASPM** policy is `default` (firmware's choice), not
  `powersupersave`.
- **PSR / Panel Replay are fully disabled** (display workaround in README).
  Windows relies on panel self-refresh. It matters most for static screens.
- **Old GPU firmware.** At boot the kernel logs
  `PXP requires PTL GSC build 1396 or newer` and a HuC version query error. The
  GSC firmware from `linux-firmware` is older than `xe` wants.
- **Already reasonable:**
  - 60 Hz panel, low brightness (30/496 during the readings)
  - VA-API decode in Zen
  - Wi-Fi power save on
  - NVMe APST at its default
  - audio power save on

## Candidate changes

Ranked by expected payoff. Each should be tried at runtime first and measured
with the logger before it goes into the config.

| # | Change | Try at runtime | Permanent form | Risk |
|---|---|---|---|---|
| 1 | Runtime PM for all devices | `sudo powertop --auto-tune`, or per device `echo auto > /sys/bus/.../power/control` (fingerprint: `/sys/bus/usb/devices/3-7/power/control`) | `powerManagement.powertop.enable = true`, or targeted udev rules | USB input lag (exclude HID / Logitech receiver) |
| 2 | PCIe ASPM `powersupersave` | `echo powersupersave \| sudo tee /sys/module/pcie_aspm/parameters/policy` | kernel param `pcie_aspm.policy=powersupersave` | Wi-Fi drops, NVMe hiccups |
| 3 | PSR1 instead of no PSR | `echo 0x2 \| sudo tee /sys/kernel/debug/dri/0000:00:02.0/i915_edp_psr_debug` | drop `xe.enable_psr=0`, keep the other two params | tearing bands come back |
| 4 | Zen video path | `about:support`: HW decode + DMABUF on. Pick 1440p, not 4K; stay fullscreen | Zen prefs in the module | — |
| 5 | VRR for fullscreen video | niri `variable-refresh-rate on-demand=true` + window rule | niri config | flicker on OLED at low refresh |
| 6 | Keep light work on LP-E cores | `intel_lpmd` (Intel Low Power Mode Daemon), if packaged and if it supports Panther Lake | service | unknown, check first |
| 7 | Fewer background wakeups | close dev servers and Electron apps; Bluetooth off when unused | — | — |
| 8 | Newer GPU firmware | — | `linux-firmware` from unstable | low |
| 9 | OLED content | dark theme / dark sites, lower brightness | — | — |

## Measuring: `power-logger`

Module: `modules/features/system/power-logger.nix` (script:
`power-logger.py` next to it), imported by this host's `configuration.nix`
as `self.nixosModules.powerLogger`. **Temporary:** remove the import when the
investigation is done.

- **Service:** `power-logger.service`, a system service that starts at boot.
  It runs as root at idle CPU and I/O priority. Each sample costs ~0.1 s CPU,
  so ~0.3% of one core at the 30 s interval.
- **Output:** one CSV per day, `/var/lib/power-logger/YYYY-MM-DD.csv`, one row
  every 30 s (aligned to the clock).
- **Check it's running:** `systemctl status power-logger`;
  `tail -n 3 /var/lib/power-logger/$(date +%F).csv`.
- **Suspend:** the first row after a resume has `suspended_s` > 0 and only
  battery columns (the deltas across a suspend are meaningless). Battery % on
  either side of the gap gives the suspend drain.

### Columns

Rates and percentages are averages over the 30 s before the row's time.

| Column | Meaning |
|---|---|
| `time`, `interval_s`, `suspended_s` | row time; length of the interval; seconds suspended inside it |
| `ac_online`, `bat_status`, `bat_pct`, `bat_mw` | charger; battery status, %, whole-system draw (instantaneous, mW; only meaningful when discharging) |
| `pkg_w`, `core_w`, `uncore_w`, `dram_w` | RAPL energy over the interval: SoC package, CPU cores, uncore (GPU, media, display engine) |
| `platform_profile`, `epp`, `pkg_temp_c` | power profile, CPU energy preference, package temperature |
| `cpu_busy_pct`, `pcore_busy_pct`, `ecore_busy_pct`, `lpe_busy_pct` | CPU busy, overall and per core type (P, E, LP-E), from `cpu_capacity` |
| `avg_mhz` | average current CPU clock at sample time |
| `irq_per_s`, `ctxsw_per_s` | interrupts and context switches per second (wakeup pressure) |
| `pc10_pct`, `s0ix_pct` | time in package C10 and in S0ix (SLP_S0) while awake. Higher is better |
| `gt0_rc6_pct`, `gt1_rc6_pct`, `gt0_mhz`, `gt1_mhz` | GPU idle (RC6) residency and current clock. gt0 = render/compute, gt1 = media |
| `gpu_rcs_pct` … `gpu_ccs_pct` | GPU engine busy summed over all clients: render, video decode (`vcs`), video enhance, copy, compute |
| `gpu_top_client` | process using the GPU most (`name:busy%`) |
| `panel_enabled`, `dpms`, `brightness_pct`, `refresh_hz`, `vrr`, `lid` | panel state and settings |
| `focused_app`, `focused_fullscreen`, `focused_title` | niri's focused window; fullscreen = window fills the output; title truncated to 80 chars |
| `wifi_rx_kbps`, `wifi_tx_kbps`, `disk_r_kbps`, `disk_w_kbps` | network and disk throughput |
| `pci_active`, `usb_active` | devices whose runtime PM is active (not suspended). Short PCI names (`14.3` = `0000:00:14.3`) |
| `top_procs` | top 5 processes by CPU, summed by name, `% of one core` |
| `logger_cpu_pct` | the logger's own CPU use |

`focused_title` is stored locally only, in `/var/lib/power-logger`. Delete the
CSVs when done if you don't want window titles kept.

### Plan for the next few days

1. **Normal use** for 2–3 days, on battery as much as possible. That gives the
   real-world mix.
2. **Controlled runs** (15 min each, on battery, same brightness, nothing else
   open), logged in the table below:
   - idle, screen on, static desktop
   - YouTube 1080p in Zen, fullscreen
   - the same video windowed
   - the same video at 1440p or 4K, fullscreen
3. **Then one change at a time** from the candidate list, repeating the
   controlled runs, starting with #1 (runtime PM) and #2 (ASPM).

### Experiment log

Write down start/end times so the rows can be matched up.

| Date | From–to | What | Brightness / Hz | Notes |
|---|---|---|---|---|
| | | | | |

## Analysis (to do)

Questions the data should answer:

- How much of `bat_mw` is the SoC (`pkg_w`) and how much is the rest (panel,
  SSD, Wi-Fi, board)? The panel share should track `brightness_pct` and
  content.
- How often does the package reach PC10, and which devices
  (`pci_active`, `usb_active`) or processes (`top_procs`, `irq_per_s`) line up
  with low `pc10_pct`?
- During video: is decode on the GPU (`gpu_vcs_pct` > 0) and how busy is the
  render engine (`gpu_rcs_pct`, compositing) fullscreen vs windowed?
- Does light work run on LP-E cores (`lpe_busy_pct`) or wake P-cores?
- What does each change from the candidate list save, in watts?
