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
# The target side is in headless.nix.
{ ... }:
{
  flake.nixosModules.wakeOnLan =
    { config, lib, pkgs, ... }:
    let
      cfg = config.my.wakeOnLan;
      ssh = lib.getExe pkgs.openssh;

      wake = name: mac: pkgs.writeShellScriptBin "wake-${name}" ''
        ${lib.getExe pkgs.wakeonlan} ${mac}
        ${lib.optionalString (cfg.relay != null) ''
          echo "Asking ${cfg.relay} to wake ${name} on its LAN..."
          if ! ${ssh} -o ConnectTimeout=10 \
            -o RemoteCommand=none -o RequestTTY=no \
            ${cfg.relay} wake-${name}; then
            echo "Relay through ${cfg.relay} failed; only the local broadcast was sent." >&2
            exit 1
          fi
        ''}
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
      };

      config.environment.systemPackages = lib.mapAttrsToList wake cfg.hosts;
    };
}
