{self, ...}: {
  flake.nixosModules.thunderbird = {...}: {
    home-manager.sharedModules = [self.homeModules.thunderbird];
  };
  flake.homeModules.thunderbird = {lib, config, pkgs, ...}: let
    toggleThunderbird = pkgs.writeShellScriptBin "toggle-thunderbird" ''
      if ! pgrep -fa '(^|/)(thunderbird|thunderbird-bin)( |$)' >/dev/null; then
        setsid -f ${lib.getExe config.programs.thunderbird.package}
        sleep 1
      fi

      if [ -n "''${NIRI_SOCKET-}" ] || [ "''${XDG_CURRENT_DESKTOP-}" = "niri" ]; then
        id=$(niri msg -j windows | ${lib.getExe pkgs.jq} -r \
          'first(.[] | select(.app_id | test("^(thunderbird|thunderbird-bin)$")) | .id) // empty')
        [ -n "$id" ] && niri msg action focus-window --id "$id"
      elif [ -n "''${UMBRIEL_SOCKET-}" ] || [ "''${XDG_CURRENT_DESKTOP-}" = "Umbriel" ]; then
        id=$(umbriel windows --json | ${lib.getExe pkgs.jq} -r \
          'first(.[] | select(.app_id | test("^(thunderbird|thunderbird-bin)$")) | .id) // empty')
        [ -n "$id" ] && umbriel msg window-focus "$id"
      elif [ -n "''${HYPRLAND_INSTANCE_SIGNATURE-}" ] || [ "''${XDG_CURRENT_DESKTOP-}" = "Hyprland" ]; then
        hyprctl dispatch togglespecialworkspace mail
      fi
    '';
  in {
    programs.thunderbird.enable = true;
    programs.thunderbird.profiles.default = {
      isDefault = true;
    };

    home.packages = [toggleThunderbird];
  };
}
