# Sluggish session after a long suspend

Investigation notes for `galaxy-book6-pro`. Status: **cause unknown**. A
related lid-switch bug is fixed, and `perf-snapshot` is in place to capture
the state next time it happens.

Last updated: 2026-12-02 (kernel 7.3.5, NixOS 25.11, niri 25.11, Noctalia v5)

## Symptoms

After the laptop has been suspended for a long time (about 16 h or more):

- On the lock screen the panel blinks off and on several times before it
  settles.
- After unlocking, the whole session is very slow, with obvious cursor lag.
- Rebooting fixes it.

## What the logs show

### When it happens

| Suspend (s2idle) | Length | Power while suspended | Result |
|---|---|---|---|
| 11-29 01:38 → 08:34 | 7 h | battery | fine |
| 11-30 00:15 → 16:07 | **16 h** | **battery** (73 → 68%) | **sluggish**, rebooted 16:08 |
| 12-01 00:17 → 17:29 | 17 h | charger (70 → 84%) | fine |
| 12-01 23:19 → 12-02 16:46 | **17.5 h** | **battery** (→ 52%) | **sluggish**, rebooted 16:47 |
| 12-02 18:44 → 19:18 | 35 min | battery | fine |

The pattern so far is a **long suspend on battery**. Battery level is not the
cause: the drain was only ~0.3%/h, and the laptop woke with 52–68% left. No
hibernate happened (`HibernateDelaySec=24h`), and the system didn't wake
during the suspend.

### Seen only on the bad resumes

- **Noctalia's first frame took 1.2–1.6 s** (normally under 0.2 s):
  ```
  [WRN] [render] renderScene took 1592.3ms total
  ```
- **niri's input handling stalled for about 1 s** right at wake:
  ```
  libinput error: event3  - Lid Switch: client bug: event processing lagging behind by 991ms
  ```
- 12-02: Noctalia's unlock animation timed out:
  `lockscreen exit transition timed out; completing unlock`.

The slowdown starts the moment the laptop wakes, before any user input. That
points at the system as a whole (CPU and/or GPU running slowly), not at one
app.

### Not seen

- No `xe`/DRM, GuC, thermal, PROCHOT or hung-task messages in the kernel log.
- No memory pressure or swapping.
- Lines that look alarming but appear on good resumes too, so they're not the
  cause:
  - `intel-ipu7 ... Failed to get runtime PM`
  - `BAT1: Failed to update battery discharge rate ... out of range`
  - Noctalia `system_bus single event dispatch took ~1.2–1.7s` (fingerprint
    device claim/release)
  - `Page flip commit failed ... Permission denied` (only during shutdown)

## Things that made it worse

### Lid sensor bounce and racing lid scripts (fixed)

On 12-02 the lid reported closed → open twice within a second at wake:

```
16:46:31.808 logind: Lid closed      16:46:31.979 logind: Lid opened
16:46:32.045 niri: lid closed/opened 16:46:33.016 niri: lid closed/opened
```

Niri starts one `niri-lid-switch` process per event, and they ran at the same
time. The "close" path is slower because it queries `niri msg outputs` first.
On the stalled system it finished *after* the "open" path, which:

- turned the panel off again after it had been turned on, which fits the
  lock-screen blinking, and
- started a lid-suspend timer with the lid open
  (`Started ... suspend-on-battery lid` at 16:46:33.71, after the last open
  event).

**Fix** (`modules/features/desktop/niri/niri.nix`, `niri-lid-switch`): only
one copy runs at a time (`flock` on
`$XDG_RUNTIME_DIR/niri-lid-switch.lock`). Each run reads the real lid state
from `/proc/acpi/button/lid/*/state` and ignores which event started it. The
last run therefore always matches the final lid state. The event argument is
only used if ACPI has no lid.

### Overdue `fstrim` on 11-30 (side issue)

The weekly `fstrim.timer` was due, so it started at the 11-30 wake (16:07:13).
It was still running when the reboot killed it 54 s later. That's extra disk
load during the bad window, but it didn't happen on 12-02, so it isn't the
main cause.

## Theories (not confirmed)

1. **Firmware power limits stuck low** after a long sleep on battery. The
   Samsung platform profile or EC limits (PL1/PL2) aren't restored, so the
   CPU and GPU run slowly.
2. **CPU stuck at low clocks**: the EPP or HWP settings are lost on resume.
3. **GPU stuck at minimum clock** or not leaving its idle state properly after
   a long s2idle (`xe` on Panther Lake is new).
4. **Display link or panel power problem**: repeated retraining on wake
   causing the blinking (less likely now that the lid race explains the
   blinking on 12-02; the 11-30 resume had no lid bounce).

None of these is logged by default, and each bad state was gone after the
reboot, so they can't be told apart from the logs alone.

## Next time it happens

**Before rebooting:**

1. Open a terminal and run:
   ```
   sudo perf-snapshot
   ```
   It takes about 10 s. Without `sudo` it still runs but skips package power
   draw, PSR status and turbostat.
2. To test theory 1, switch the power profile in Noctalia's control center
   (e.g. balanced → performance → balanced). If the lag clears, the firmware
   limits were stuck. Run `sudo perf-snapshot` again afterwards so there's a
   before/after pair.
3. Note whether the laptop was on battery while suspended, and for how long.

Then reboot as usual.

## `perf-snapshot`

Module: `modules/features/system/perf-snapshot.nix`
(`self.nixosModules.perfSnapshot`, imported by this host).

Output: printed and saved to
`~/.local/state/perf-snapshot/<YYYYMMDD-HHMMSS>.txt` (owned by your user even
when run with `sudo`).

| Section | What it shows | What to look for when sluggish |
|---|---|---|
| Header | time, uptime, last suspend/resume, lid state | confirms it's right after a resume |
| Power source | charger online, battery %, draw (mW) | |
| Profiles | `platform_profile`, `powerprofilesctl`, governor, EPP, `no_turbo`, pstate min/max % | mismatch between ppd and the platform profile; `max_perf_pct` below 100; `no_turbo=1` |
| CPU frequency | per-CPU max/min, three current samples | max capped low; current stuck at 400 MHz even under load |
| CPU thermal throttle counters | package/core throttle counts since boot | rising counters |
| Power limits (RAPL) | long/short/peak limits for `intel-rapl` and `intel-rapl-mmio`; package power over 2 s (sudo) | `intel-rapl-mmio` long_term much lower than the profile's normal PL1 (16 / 32 / 35 W, see README) |
| GPU (xe) | per-GT act/cur/min/max/rpn/rpe/rp0 MHz, throttle status and reasons, RC6 residency | `max` lowered to `rpn`; any `reason_*=1` (especially `pl1`, `prochot`) |
| Load and pressure | loadavg, CPU/memory/IO PSI, `free` | high `some avg10` |
| Top processes / D state | top CPU users; processes stuck in uninterruptible I/O | a runaway process; things blocked in D |
| Thermal zones | all zone temperatures | |
| PSR status (sudo) | `i915_edp_psr_status` | should say disabled (see the PSR workaround in README) |
| turbostat (sudo) | 5 s summary: Busy%, Bzy_MHz, PkgWatt, GFXWatt, GFXMHz, package C-states, SYS%LPI | low `Bzy_MHz` while busy; low `PkgWatt` with high Busy% (a power cap) |
| Kernel log | warnings and worse since the last resume | anything new from `xe`, ACPI, thermal |

Baseline (2026-12-02, healthy, on battery, power-saver, idle-ish):
`platform_profile=low-power`, EPP `power` on all CPUs, `intel-rapl-mmio`
long_term 16 W / short_term 80 W, CPU clocks between 400 and 1500 MHz, GPU
gt0 900–2450 MHz with no throttle reasons, all throttle counters 0. Take a
fresh baseline on the same profile as the bad snapshot for a fair comparison.

## Open items

- [ ] Capture a snapshot during a bad resume and compare it with a baseline.
- [ ] Check whether it ever happens after a long suspend *on the charger*.
- [ ] If it's the firmware limits: re-apply the power profile automatically on
      resume (e.g. a `systemd-sleep` post hook that cycles
      `/sys/firmware/acpi/platform_profile`).
- [ ] If it's the GPU or display: retest on a newer kernel and report upstream
      (drm/xe).
- [ ] Consider dropping `Persistent=true` on `fstrim.timer`, or delaying it, so
      it doesn't start at the moment of wake.
