# Wake-on-LAN sender — a `wake-<name>` command per machine in
# my.wakeOnLan.hosts, which broadcasts a magic packet on the local network.
#
# The packet is a LAN broadcast: it doesn't cross routers or Tailscale. With
# my.wakeOnLan.relay set, the command also runs `wake-<name>` on that host
# over SSH, so it works away from home too. The relay must be on the target's
# LAN and import this module with the same host names (hp-server does). Both
# are always tried, so at home the local broadcast wakes it even if the relay
# is down; extra magic packets are harmless.
#
# my.wakeOnLan.afterWake.<name> then waits for the machine to come up and
# runs a command on it over SSH, retrying until it succeeds (the machine
# booting, then its desktop session starting). The machine can't tell a
# Wake-on-LAN boot from a power-button boot, so this is the only place that
# knows it was woken remotely. SSH must work without prompts (key in the
# agent, host key known). Ctrl-C stops waiting; the machine still wakes.
#
# The target side is in headless.nix.
{ ... }:
{
  flake.nixosModules.wakeOnLan =
    { config, lib, pkgs, ... }:
    let
      cfg = config.my.wakeOnLan;
      ssh = lib.getExe pkgs.openssh;
      sshOpts = "-n -o ConnectTimeout=5 -o BatchMode=yes -o RemoteCommand=none -o RequestTTY=no -o ClearAllForwardings=yes";

      afterWake = name: a: ''
        echo "Waiting for ${name} to come up, then running '${a.command}' (up to ${toString a.timeout}s)..."
        deadline=$((SECONDS + ${toString a.timeout}))
        until err=$(${ssh} ${sshOpts} ${a.ssh} ${lib.escapeShellArg a.command} 2>&1); do
          if [ "$SECONDS" -ge "$deadline" ]; then
            echo "Gave up after ${toString a.timeout}s. Last error:" >&2
            echo "$err" >&2
            exit 1
          fi
          sleep 5
        done
        echo "Done: ran '${a.command}' on ${name}."
      '';

      wake = name: mac: pkgs.writeShellScriptBin "wake-${name}" ''
        status=0
        ${lib.getExe pkgs.wakeonlan} ${mac}
        ${lib.optionalString (cfg.relay != null) ''
          echo "Asking ${cfg.relay} to wake ${name} on its LAN..."
          if ! ${ssh} -o ConnectTimeout=10 -o RemoteCommand=none -o RequestTTY=no \
            ${cfg.relay} wake-${name}; then
            echo "Relay through ${cfg.relay} failed; only the local broadcast was sent." >&2
            status=1
          fi
        ''}
        ${lib.optionalString (cfg.afterWake ? ${name}) (afterWake name cfg.afterWake.${name})}
        exit $status
      '';
    in
    {
      options.my.wakeOnLan = {
        hosts = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = { };
          example = { workstation = "9c:6b:00:a1:47:34"; };
          description = "Machines to wake, by name, with the MAC address of their wired network card";
        };
        relay = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "server-tailscale";
          description = "SSH host (or ~/.ssh/config alias) on the targets' LAN that also sends the packet, for waking them from elsewhere (over Tailscale)";
        };
        afterWake = lib.mkOption {
          default = { };
          description = "Per machine in `hosts`: a command to run on it over SSH once it is up";
          type = lib.types.attrsOf (
            lib.types.submodule {
              options = {
                ssh = lib.mkOption {
                  type = lib.types.str;
                  example = "workstation-tailscale";
                  description = "SSH host (or ~/.ssh/config alias) of the woken machine";
                };
                command = lib.mkOption {
                  type = lib.types.str;
                  example = "umbriel-toggle-monitors off";
                  description = "Command to run; retried until it exits 0";
                };
                timeout = lib.mkOption {
                  type = lib.types.ints.positive;
                  default = 300;
                  description = "Seconds to keep retrying before giving up";
                };
              };
            }
          );
        };
      };

      config = {
        assertions = lib.mapAttrsToList (name: _: {
          assertion = cfg.hosts ? ${name};
          message = "my.wakeOnLan.afterWake.${name}: no such host in my.wakeOnLan.hosts";
        }) cfg.afterWake;

        environment.systemPackages = lib.mapAttrsToList wake cfg.hosts;
      };
    };
}
