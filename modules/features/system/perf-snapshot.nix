# Perf snapshot — capture CPU/GPU/power state while the system feels slow
# Written for the Galaxy Book6 Pro's sluggish-after-long-suspend problem
# (see hosts/galaxy-book6-pro/README.md). Run `sudo perf-snapshot` *before*
# rebooting; without sudo, RAPL energy, turbostat and PSR status are skipped.
# Each run is saved to ~/.local/state/perf-snapshot/<timestamp>.txt.
{...}: {
  flake.nixosModules.perfSnapshot = {pkgs, config, ...}: let
    perf-snapshot = pkgs.writeShellScriptBin "perf-snapshot" ''
      export PATH=${pkgs.lib.makeBinPath (with pkgs; [
        coreutils gawk gnugrep gnused procps util-linux systemd jq
        config.boot.kernelPackages.turbostat
      ])}:$PATH

      user=''${SUDO_USER:-$USER}
      home=$(getent passwd "$user" | cut -d: -f6)
      dir="$home/.local/state/perf-snapshot"
      mkdir -p "$dir"
      out="$dir/$(date +%Y%m%d-%H%M%S).txt"

      sec() { printf '\n=== %s ===\n' "$1"; }
      val() { [ -r "$1" ] && cat "$1" 2>/dev/null || echo "n/a"; }
      # "value: count" summary of one sysfs file across all CPUs
      percpu() { cat /sys/devices/system/cpu/cpu[0-9]*/"$1" 2>/dev/null | sort | uniq -c | awk '{printf "%s×%s ", $1, $2}'; echo; }

      {
        echo "perf-snapshot $(date -Is) on $(hostname), kernel $(uname -r), uid $EUID"
        echo "uptime: $(uptime)"
        echo "last resume: $(journalctl -k -b -g 'PM: suspend exit' -n1 -o short-iso --no-pager -q 2>/dev/null | cut -d' ' -f1)"
        echo "last suspend: $(journalctl -k -b -g 'PM: suspend entry' -n1 -o short-iso --no-pager -q 2>/dev/null | cut -d' ' -f1)"
        echo "lid: $(cat /proc/acpi/button/lid/*/state 2>/dev/null | awk '{print $2}')"

        sec "Power source"
        for ps in /sys/class/power_supply/*; do
          case "$(val "$ps/type")" in
            Mains) echo "$(basename "$ps") online=$(val "$ps/online")" ;;
            Battery) echo "$(basename "$ps") $(val "$ps/status") $(val "$ps/capacity")%" \
              "draw=$(awk '{getline v < "'"$ps/voltage_now"'"; printf "%d", $1 * v / 1e9}' "$ps/current_now" 2>/dev/null) mW" ;;
          esac
        done

        sec "Profiles"
        echo "platform_profile: $(val /sys/firmware/acpi/platform_profile)"
        echo "powerprofilesctl: $(${pkgs.power-profiles-daemon}/bin/powerprofilesctl get 2>&1)"
        echo "governor:  $(percpu cpufreq/scaling_governor)"
        echo "EPP:       $(percpu cpufreq/energy_performance_preference)"
        echo "no_turbo:  $(val /sys/devices/system/cpu/intel_pstate/no_turbo)"
        echo "pstate min/max perf %: $(val /sys/devices/system/cpu/intel_pstate/min_perf_pct) / $(val /sys/devices/system/cpu/intel_pstate/max_perf_pct)"

        sec "CPU frequency (MHz)"
        echo "scaling_max: $(cat /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_max_freq | awk '{printf "%d ", $1/1000}')"
        echo "scaling_min: $(cat /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_min_freq | awk '{printf "%d ", $1/1000}')"
        for i in 1 2 3; do
          echo "cur[$i]:     $(cat /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_cur_freq | awk '{printf "%d ", $1/1000}')"
          sleep 0.5
        done

        sec "CPU thermal throttle counters (summed over CPUs; since boot)"
        for f in package_throttle_count package_throttle_total_time_ms core_throttle_count core_throttle_total_time_ms; do
          echo "$f: $(cat /sys/devices/system/cpu/cpu[0-9]*/thermal_throttle/$f 2>/dev/null | awk '{s+=$1} END {print s}')"
        done

        sec "Power limits (RAPL, W)"
        for z in /sys/class/powercap/intel-rapl:* /sys/class/powercap/intel-rapl-mmio:*; do
          [ -r "$z/name" ] || continue
          line="$(basename "$z") $(val "$z/name") enabled=$(val "$z/enabled"):"
          for c in "$z"/constraint_*_name; do
            n=''${c%_name}
            line="$line $(val "$c")=$(awk '{printf "%g", $1/1e6}' "''${n}_power_limit_uw" 2>/dev/null)"
          done
          echo "$line"
        done
        if [ -r /sys/class/powercap/intel-rapl:0/energy_uj ]; then
          e1=$(cat /sys/class/powercap/intel-rapl:0/energy_uj); sleep 2
          e2=$(cat /sys/class/powercap/intel-rapl:0/energy_uj)
          echo "package power over 2 s: $(awk -v a="$e1" -v b="$e2" 'BEGIN {printf "%.2f W", (b-a)/2e6}')"
        fi

        sec "GPU (xe) frequency (MHz) and throttle"
        for gt in /sys/class/drm/card*/device/tile*/gt*; do
          f=$gt/freq0
          [ -d "$f" ] || continue
          echo "$(basename "$gt"): act=$(val "$f/act_freq") cur=$(val "$f/cur_freq") min=$(val "$f/min_freq") max=$(val "$f/max_freq") rpn=$(val "$f/rpn_freq") rpe=$(val "$f/rpe_freq") rp0=$(val "$f/rp0_freq")"
          echo "  throttle status=$(val "$f/throttle/status") reasons=$(val "$f/throttle/reasons")"
          for r in "$f"/throttle/reason_*; do printf '  %s=%s' "$(basename "$r")" "$(val "$r")"; done; echo
          [ -r "$gt/gtidle/idle_residency_ms" ] && echo "  rc6 idle_residency_ms=$(val "$gt/gtidle/idle_residency_ms") status=$(val "$gt/gtidle/idle_status")"
        done

        sec "Load and pressure"
        cat /proc/loadavg
        for p in cpu memory io; do echo "$p: $(head -1 /proc/pressure/$p)"; done
        free -m
        sec "Top processes by CPU"
        ps -eo pid,user,%cpu,%mem,stat,etime,comm --sort=-%cpu | head -15
        sec "Processes in D state"
        ps -eo pid,stat,wchan:32,comm | awk 'NR==1 || $2 ~ /^D/'

        sec "Thermal zones (°C)"
        for z in /sys/class/thermal/thermal_zone*; do
          echo "$(val "$z/type"): $(awk '{printf "%.1f", $1/1000}' "$z/temp" 2>/dev/null)"
        done

        if [ "$EUID" -eq 0 ]; then
          sec "PSR status"
          cat /sys/kernel/debug/dri/0000:00:02.0/i915_edp_psr_status 2>&1 | head -15
          sec "turbostat (5 s)"
          turbostat --quiet --show Busy%,Bzy_MHz,TSC_MHz,IRQ,CoreTmp,PkgTmp,PkgWatt,CorWatt,GFXWatt,GFXMHz,Pkg%pc2,Pkg%pc6,Pkg%pc10,SYS%LPI \
            --Summary --interval 5 --num_iterations 1 2>&1
        else
          sec "Skipped (needs sudo): RAPL energy, PSR status, turbostat"
        fi

        sec "Kernel log since last resume (warnings and worse)"
        since=$(journalctl -k -b -g 'PM: suspend exit' -n1 -o short-iso --no-pager -q 2>/dev/null | cut -d' ' -f1)
        journalctl -k -b -p warning --no-pager -o short-iso ''${since:+--since "$since"} 2>/dev/null | tail -40
      } 2>&1 | tee "$out"

      [ -n "''${SUDO_USER:-}" ] && chown -R "$SUDO_USER": "$dir"
      echo
      echo "Saved to $out"
    '';
  in {
    environment.systemPackages = [perf-snapshot];
  };
}
