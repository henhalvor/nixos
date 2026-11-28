{
  self,
  inputs,
  ...
}: let
  # KDE Connect from unstable: 26.04+ exposes `reachableAddresses` over D-Bus,
  # which the Noctalia AndroidConnect plugin uses to match the KDE Connect
  # device to its wireless adb connection (25.08 on stable lacks it).
  #
  # Unstable is on a newer Qt than the system's qt6ct, and Qt ignores a
  # platform theme plugin built for another Qt minor version ("Ignoring QPA
  # plugin due to mismatching Qt versions"), so the apps fell back to unthemed
  # defaults. Adding unstable's qt6ct to the build puts a matching plugin in
  # the Qt wrapper's QT_PLUGIN_PATH.
  kdeconnectFor = pkgs: let
    unstable = inputs.nixpkgs-unstable.legacyPackages.${pkgs.stdenv.hostPlatform.system};
  in
    unstable.kdePackages.kdeconnect-kde.overrideAttrs (old: {
      buildInputs = (old.buildInputs or []) ++ [unstable.qt6Packages.qt6ct];
    });
in {
  flake.nixosModules.kdeconnect = {pkgs, ...}: {
    home-manager.sharedModules = [self.homeModules.kdeconnect];

    programs.kdeconnect = {
      enable = true;
      package = kdeconnectFor pkgs;
    };

    networking.firewall = rec {
      allowedTCPPortRanges = [
        {
          from = 1714;
          to = 1764;
        }
      ];
      allowedUDPPortRanges = allowedTCPPortRanges;
    };
  };

  flake.homeModules.kdeconnect = {pkgs, ...}: {
    services.kdeconnect = {
      enable = true;
      package = kdeconnectFor pkgs;
    };
  };
}
