# Headless desktop — run the Umbriel desktop with no monitor or keyboard and
# use it over SSH and VNC (wayvnc.nix). Still works with a monitor plugged in.
#
# SDDM logs `my.headless.user` straight into the default session at boot,
# and that session locks itself right away, so a monitor plugged in later
# never shows an unlocked desktop. wayvnc only runs inside a session, so
# without autologin there would be nothing to connect to after a reboot.
# Relogin starts a new session if the compositor crashes or you log out.
#
# The session also locks when the last VNC client disconnects (or wayvnc
# stops), so a desktop left unlocked over VNC doesn't stay that way.
# Unlocking goes through the `login` PAM service, which also unlocks the
# GNOME keyring that autologin leaves locked.
#
# With no monitor attached, Umbriel moves the workspaces of absent outputs to
# the `vnc` virtual output, and back when a monitor appears.
#
# Wake-on-LAN (magic packet) is enabled on wired NetworkManager connections;
# wake the machine with `wake-<host>` on hp-server (wake-on-lan.nix). Also
# needs WoL on, and ErP/deep power saving off, in the firmware.
#
# The hardware watchdog reboots the machine if the kernel hangs.
#
# Recovery over SSH:
#   systemctl --user restart wayvnc          VNC stopped answering
#   sudo systemctl restart display-manager   session stuck (autologs in again)
#   systemctl --user status lock-at-login    session didn't lock at login
#
# Requires: wayvnc and Noctalia v5 (its lock screen).
{ self, ... }:
{
  flake.nixosModules.headless =
    { config, lib, ... }:
    let
      cfg = config.my.headless;
    in
    {
      options.my.headless = {
        user = lib.mkOption {
          type = lib.types.str;
          description = "User SDDM logs in automatically at boot";
        };
        watchdogSec = lib.mkOption {
          type = lib.types.str;
          default = "30s";
          description = "Hardware watchdog timeout; the machine reboots if systemd stops petting it this long";
        };
      };

      config = {
        assertions = [
          {
            assertion = config.users.users ? ${cfg.user};
            message = "my.headless.user: no user named ${cfg.user}";
          }
          {
            assertion = config.my ? wayvnc;
            message = "headless needs the wayvnc module: without it there's no way into the desktop";
          }
          {
            assertion = (config.my.noctalia.version or null) == "v5";
            message = "headless locks the session with Noctalia v5's lock screen (my.noctalia.version = \"v5\")";
          }
        ];

        services.displayManager.autoLogin = {
          enable = true;
          inherit (cfg) user;
        };
        services.displayManager.sddm.autoLogin.relogin = true;

        # 64 = magic packet. Global default for every connection that leaves
        # wake-on-lan at "default"; Wi-Fi ignores it.
        networking.networkmanager.settings.connection."ethernet.wake-on-lan" = 64;

        systemd.settings.Manager.RuntimeWatchdogSec = cfg.watchdogSec;

        home-manager.users.${cfg.user}.imports = [ self.homeModules.headless ];
      };
    };

  flake.homeModules.headless =
    { config, lib, pkgs, ... }:
    let
      noctalia = lib.getExe' config.programs.noctalia.package "noctalia";
      wayvncctl = lib.getExe' pkgs.wayvnc "wayvncctl";
      jq = lib.getExe pkgs.jq;

      # Noctalia's IPC may not be up yet when the session target starts.
      lockAtLogin = pkgs.writeShellScript "lock-at-login" ''
        for _ in $(seq 60); do
          ${noctalia} msg session lock && exit 0
          sleep 1
        done
        echo "could not lock the session: Noctalia never answered" >&2
        exit 1
      '';

      # wayvncctl prints one JSON-RPC event per line; connection_count is the
      # number of clients left. wayvnc-shutdown covers wayvnc stopping or
      # crashing with clients connected, which sends no disconnect events.
      lockOnVncDisconnect = pkgs.writeShellScript "lock-on-vnc-disconnect" ''
        set -o pipefail
        ${wayvncctl} --wait --reconnect --json event-receive \
          | ${jq} --unbuffered -c 'select(
              (.method == "client-disconnected" and .params.connection_count == 0)
              or .method == "wayvnc-shutdown")' \
          | while read -r event; do
              echo "locking: $event"
              ${noctalia} msg session lock || echo "lock failed" >&2
            done
      '';
    in
    {
      systemd.user.services.lock-at-login = {
        Unit = {
          Description = "Lock the autologged-in session";
          PartOf = [ "umbriel-session.target" ];
          After = [
            "umbriel-session.target"
            "noctalia.service"
          ];
          # Lock once per session, not again on every Home Manager switch.
          X-SwitchMethod = "keep-old";
        };
        Service = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${lockAtLogin}";
        };
        Install.WantedBy = [ "umbriel-session.target" ];
      };

      systemd.user.services.lock-on-vnc-disconnect = {
        Unit = {
          Description = "Lock the session when the last VNC client disconnects";
          PartOf = [ "umbriel-session.target" ];
          After = [
            "umbriel-session.target"
            "wayvnc.service"
          ];
        };
        Service = {
          ExecStart = "${lockOnVncDisconnect}";
          Restart = "always";
          RestartSec = 3;
        };
        Install.WantedBy = [ "umbriel-session.target" ];
      };
    };
}
