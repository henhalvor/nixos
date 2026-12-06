# Battery life analysis: first `power-logger` run

What 3½ days of `power-logger` data say about where the power goes. Background,
the candidate list and the logger's columns are in
[battery-life.md](battery-life.md).

- **Data:** `/var/lib/power-logger/2026-12-02.csv` … `2026-12-06.csv`
  (2026-12-02 21:52 → 2026-12-06 09:37), 3,466 rows at 30 s.
- **On battery, awake:** 23.5 h, 112 Wh used, **4.79 W average**.
- **Settings the whole time:** `low-power` platform profile, EPP `power`,
  60 Hz, VRR off, brightness 1–21% (median 6%).
- **No controlled runs yet.** The experiment log is empty, so everything below
  comes from normal use.
- Figures are medians of 30 s rows unless marked as averages. `rest` means
  battery draw minus RAPL package power: panel, RAM, SSD, Wi-Fi, voltage
  regulator losses and the rest of the board.

## Summary

1. **The baseline is fine. The gap is the cost of activity.** With the screen
   on and nothing happening, the laptop draws about **3.2 W**. That's already
   close to the Windows average of 3.3–3.5 W. Browsing and video add about
   **+2.3 W** on top, to about **5.5 W**. That increment is the whole gap to
   Windows.
2. **Every watt the SoC burns costs about 1.8 W at the battery.** RAM,
   regulator losses and Wi-Fi rise with SoC load. A regression over all
   screen-on rows gives `battery ≈ 1.9 W + 1.76 × pkg_w` (R² 0.51). Cutting
   SoC work pays off almost double.
3. **Video in the browser is expensive in CPU, not in decode.** Hardware
   decode works: the video engine is ~5% busy. During video, though:
   - Zen uses about 85% of one core (main process 46%, content process 38%).
   - niri uses 19% of a core.
   - The GPU render engine is 13% busy.
   - There are ~8,800 interrupts/s.
   - **PC10 is 0%**: the package never reaches deep idle.

   Brave shows the same pattern (86% of a core, 5.1 W). So this is the browser
   video path on Wayland plus compositing, not something specific to Zen.
4. **Media is most of the battery use.** Video rows (video engine busy > 3%)
   used 36% of the energy. Half of the remaining "active" rows also had audio
   and the media decoder process running.
5. **The panel costs about 1.9 W even at low brightness.** Brightness itself
   barely matters, at about 0.02 W per brightness %. The cost is having the
   panel on at all (no PSR) and what's on it (OLED).
6. **Devices pinned on set a floor.** The same 15 PCI devices are active in
   100% of rows, screen on or off: the NVMe, Wi-Fi, the sensor hub, and the
   xHCI controller held up by the fingerprint reader. With the screen off and
   the CPU 1.4% busy, the package still draws 0.67 W. PC10 is only 52% of the
   time, and **S0ix is 0% across the whole dataset.**
7. **Suspend is fine.** It drains 0.27–0.39 %/h (≈0.2–0.25 W), roughly 10
   days to empty. That's not where the hours go.

## Where the energy went

On battery, awake. Rows are classified in this order: panel off; video
(`gpu_vcs_pct` > 3); quiet (CPU < 4% busy); otherwise active.

| State | Hours | Energy | Average draw | Package (median) | PC10 (median) |
|---|---|---|---|---|---|
| Panel off (locked or lid closed, before suspend) | 3.7 h | 5.4 Wh | 1.43 W | 0.67 W | 52% |
| Screen on, quiet | 1.2 h | 4.2 Wh | 3.43 W | 0.86 W | 42% |
| Screen on, active (browsing, coding, background media) | 11.2 h | 62.2 Wh | 5.54 W | ~2.0 W | ~0% |
| Screen on, video | 7.3 h | 40.5 Wh | 5.58 W | 2.15 W | 0% |
| **Total** | **23.5 h** | **112 Wh** | **4.79 W** | | |

At 4.79 W, a full ~67 Wh battery lasts about **14 h** awake. At 3.4 W it
would last about 20 h.

### The ladder, step by step (medians)

| Step | Battery | Package | Rest | What's added |
|---|---|---|---|---|
| Panel off, idle | 1.33 W | 0.67 W | 0.63 W | baseline: devices pinned on, no S0ix |
| Screen on, quiet | 3.21 W | 0.86 W | 2.26 W | **+1.9 W panel**, almost all outside the SoC |
| Screen on, video in Zen | 5.57 W | 2.15 W | 3.46 W | **+1.3 W SoC, +1.2 W rest** |

Within the +1.2 W of `rest` during video:
- RAPL `dram` rises from 0.22 to 0.50 W.
- Wi-Fi streams about 2 Mbit/s.
- The rest is mostly regulator losses and OLED content (video is brighter than
  a dark terminal).

## Video in detail

Screen-on rows with the video engine busy > 3%. Medians.

| | Zen (749 rows, 6.2 h) | Brave (110 rows, 0.9 h) |
|---|---|---|
| Battery | 5.57 W | 5.06 W |
| Package / cores / uncore | 2.15 / 0.37 / 0.43 W | 1.86 / 0.39 / 0.24 W |
| CPU busy (all cores) | 9.9% | 9.2% |
| Browser CPU, % of one core | 46 (main) + 38 (content) + 7 (decoder) | 86 |
| niri CPU, % of one core | 19 | 13 |
| GPU render busy / video decode busy | 13% / 5.5% | 8% / 5% |
| GPU render engine idle (RC6) | 76% | 86% |
| Interrupts/s, context switches/s | 8,800 / 16,000 | 8,100 / 12,000 |
| PC10 | 0% | 0.6% |
| Wi-Fi receive | 2.1 Mbit/s | 16 Mbit/s |

- **Decode is on the GPU.** The CPU and render work around it is the cost:
  the browser copying or compositing frames, then niri compositing the whole
  screen 60 times a second.
- **No fullscreen video was recorded.** `focused_fullscreen` was 0 in every
  row. Either fullscreen video was never used, or the check (window size equal
  to the output's logical size, 1645×1028 at scale 1.75) misses by a
  rounding pixel. In fullscreen niri can scan the video out directly, which is
  the cheap path. This needs a controlled run before any conclusion.
- **Render load drives power.** Splitting the active rows into quartiles of
  GPU render busy, battery draw rises from 4.5 to 5.3, 5.6 and 6.1 W, and
  niri's CPU from 11% to 20% of a core.

## Devices, interrupts, cores

- **Always active** (runtime PM status `active` in 100% of rows, screen on and
  off):
  - `00.0`, `02.0` (GPU), `04.0`, `06.0` (NVMe root port), `0a.0`, `12.0`
    (sensor hub), `13.0`, `14.0` (xHCI), `14.2`, `14.3` (Wi-Fi), `14.7`,
    `18.0`, `1f.0`, `1f.5`, `01:00.0` (NVMe)
  - USB `3-7` (Goodix fingerprint reader)

  Live check on 2026-12-06: all of these are `power/control=on` except `02.0`,
  `06.0` and `14.0`. Those three are `auto`, but each is held up by a child
  that is pinned on: `06.0` by the NVMe, `14.0` by the fingerprint reader. The
  devices that do allow runtime PM do suspend: `15.x`, `16.0`, `1f.4`, `0d.x`,
  `07.x`.
- **S0ix (`s0ix_pct`) was 0% in every row**, including the panel-off stretches.
  Something keeps the platform out of S0ix while awake. Pinned-on devices are
  the prime suspect.
- **Interrupts.** A 10 s sample (2026-12-06, on AC, browsing) gave 6,600
  interrupts/s:
  - local timer 4,600/s, which follows process wakeups (browser, niri)
  - `i2c_designware.0` 1,230/s: the touchpad, which was in use
  - xe 150/s
  - Wi-Fi and NVMe are small

  The quiet rows run at 1,700/s, so the interrupt load comes from activity,
  not from a device storm.
- **Cores.** With the screen on, P-cores and E-cores are equally busy (10.3%
  and 10.4%), and the LP-E cores less so (6.3%). Light work is not kept on the
  LP-E island.

## Background processes

Average % of one core across screen-on battery rows, from the top-5 lists:

| Process | % of one core |
|---|---|
| Zen content (`Isolated Web Co`) | 39 |
| Zen main | 36 |
| niri | 16 |
| Brave | 10 |
| Electron (T3 Code, kalk) | 6 |
| Firefox media decoder (`RDD Process`) | 5 |
| WirePlumber | 4 |

With the screen off, the leftovers are Zen content 7% and Electron 5%. The
`kalk` dev server seen in the first readings did not recur.

## Side notes

- **Sluggish resume** ([sluggish-resume.md](sluggish-resume.md)). Two long
  suspends on battery were logged: 15.4 h (resumed 12-03 16:00) and 16.7 h
  (12-04 17:01). Both resumed normally, with package ~1.7 W, CPU ~8–11% busy
  and normal clocks in the first 3 minutes. The problem did not recur.
- **Lid closed, awake.** The 20-minute lid-suspend delay costs about 0.5 Wh
  (1.4 W × 20 min) per lid close. That's minor.
- **Logger quirks:**
  - `focused_fullscreen` was never 1 (see above).
  - `pc10_pct` goes negative in a few rows after a counter reset; clip to 0.
  - The logger itself uses 0.33% of one core.

## What to do next, in order

The data points at three levers: the browser video path, the devices pinned
on, and the panel. The controlled runs come first, because they decide how
much each lever is worth.

1. **Controlled video runs**, 15 min each on battery at the same brightness.
   Write the times in the experiment log in `battery-life.md`.
   - **The same video in mpv** (`hwdec=vaapi`), windowed and fullscreen. This
     is the reference for what the hardware needs. If mpv lands near 3.5 W,
     the browser path is the problem.
   - **Zen, windowed and fullscreen.** First make sure fullscreen is detected
     (watch `focused_fullscreen` in the CSV while fullscreen; fix the check if
     it stays 0).
   - **Brave**, the same pair.
2. **Browser video path.** If mpv is much cheaper, look at how Zen composites
   video on Wayland (`about:support` → Compositing; try the WebRender native
   compositor, i.e. Wayland subsurfaces for video). Prefer fullscreen for
   long videos so niri can scan out directly. Target: take most of the +1.3 W
   SoC cost away. At ×1.8 that's up to ~2 W at the battery.
3. **Runtime PM for the pinned devices** (candidate #1). Success shows up in
   the panel-off rows as a package below 0.67 W, higher PC10 and S0ix above 0,
   and in screen-on rows as a lower floor. Exclude HID devices and the Logitech
   receiver.
4. **PSR1** (candidate #3). This targets the ~1.9 W the panel costs while
   quiet. Measure the quiet screen-on rows before and after, and watch for the
   tearing bands.
5. **Dark content** (candidate #9). OLED draws less on dark pixels, and
   brightness barely matters here, so dark sites and themes are the cheap
   win.
6. **LP-E containment** (candidate #6, `intel_lpmd`). P-cores are as busy as
   E-cores in light use. Lower priority until 1–3 are done.

Not worth chasing now:
- suspend drain
- brightness level
- Wi-Fi power save
- the lid-suspend delay
