# Power logger — background sampler for battery-life investigation
# Appends one CSV row every 30 s to /var/lib/power-logger/<date>.csv:
# battery draw, RAPL package/core/uncore power, CPU load per core type,
# PC10/S0ix residency, GPU engine busy, display state, focused window,
# top processes, devices kept awake. See hosts/galaxy-book6-pro/battery-life.md.
#
# Runs as root (RAPL energy and other users' DRM fdinfo need it) at the
# lowest CPU and I/O priority. Costs ~0.1 s CPU per sample. Remove the import
# when the investigation is done; the CSVs stay in /var/lib/power-logger.
{...}: {
  flake.nixosModules.powerLogger = {pkgs, ...}: let
    power-logger = pkgs.writeScriptBin "power-logger" ''
      #!${pkgs.python3}/bin/python3
      ${builtins.readFile ./power-logger.py}
    '';
  in {
    environment.systemPackages = [power-logger];

    systemd.services.power-logger = {
      description = "Battery and SoC power sampler";
      wantedBy = ["multi-user.target"];
      environment.POWER_LOGGER_INTERVAL = "30";
      serviceConfig = {
        ExecStart = "${power-logger}/bin/power-logger";
        StateDirectory = "power-logger";
        StateDirectoryMode = "0755";
        Restart = "always";
        RestartSec = 30;
        Nice = 19;
        IOSchedulingClass = "idle";
        CPUSchedulingPolicy = "idle";
        # Read-mostly sandbox. /proc, /sys and the niri socket stay visible.
        ProtectSystem = "strict";
        PrivateTmp = true;
        NoNewPrivileges = true;
      };
    };
  };
}
