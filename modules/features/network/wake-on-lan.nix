# Wake-on-LAN sender — a `wake-<name>` command per machine in
# my.wakeOnLan.hosts, which broadcasts a magic packet on the local network.
# Run it from a machine on the same LAN as the target, e.g. from a laptop:
#   ssh hp-server-1.tail37a5eb.ts.net wake-workstation
# The target side is in headless.nix.
{ ... }:
{
  flake.nixosModules.wakeOnLan =
    { config, lib, pkgs, ... }:
    {
      options.my.wakeOnLan.hosts = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = { };
        example = { workstation = "9c:6b:00:a1:47:34"; };
        description = "Machines to wake, by name, with the MAC address of their wired network card";
      };

      config.environment.systemPackages = lib.mapAttrsToList (
        name: mac: pkgs.writeShellScriptBin "wake-${name}" "exec ${lib.getExe pkgs.wakeonlan} ${mac}"
      ) config.my.wakeOnLan.hosts;
    };
}
