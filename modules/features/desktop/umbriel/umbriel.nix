# Umbriel — wlroots Wayland compositor from the Noctalia project
#
# The NixOS module comes from the umbriel flake: it installs the compositor,
# registers the "umbriel" display-manager session and wires
# xdg-desktop-portal-umbriel (screen sharing). The settings below are
# written by Home Manager to ~/.config/umbriel/config.toml, which Umbriel
# reloads on save. `autostart`, `[environment]` and `xwayland` need a
# session restart.
#
# The config is a port of the niri module (keybinds, window rules,
# workspaces). The host variant is picked from the hostname, like niri.
#
# Check the generated config without a session:
#   umbriel config validate -c ~/.config/umbriel/config.toml
# List every key the installed binary accepts:
#   umbriel config schema
{
  self,
  inputs,
  ...
}:
{
  flake.nixosModules.umbriel =
    { lib, ... }:
    {
      imports = [ inputs.umbriel.nixosModules.default ];

      options.my.umbriel.laptopPanelMode = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "2880x1800@60";
        description = "Startup mode for the laptop's built-in panel (eDP-1). null lets Umbriel pick the preferred mode";
      };

      options.my.umbriel.laptopPanelScale = lib.mkOption {
        type = lib.types.nullOr lib.types.float;
        default = null;
        example = 1.5;
        description = "Startup scale for the laptop's built-in panel (eDP-1). null keeps Umbriel's default of 1.0";
      };

      config = {
        programs.umbriel.enable = true;

        security.pam.services.swaylock = { };
        programs.light.enable = true;

        home-manager.sharedModules = [ self.homeModules.umbriel ];
      };
    };

  flake.homeModules.umbriel =
    {
      config,
      lib,
      pkgs,
      osConfig,
      ...
    }:
    let
      isWorkstation = osConfig.networking.hostName == "workstation";
      isV5 = (osConfig.my.noctalia.version or "v4") == "v5";
      laptopPanelMode = osConfig.my.umbriel.laptopPanelMode;
      laptopPanelScale = osConfig.my.umbriel.laptopPanelScale;
      umbriel = lib.getExe osConfig.programs.umbriel.package;
      jq = lib.getExe pkgs.jq;
      terminal = config.my.desktop.terminal;
      browser = config.my.desktop.browser;

      # Lid switch. Powers the panel off on close when no external output is
      # on, then runs the swayidle module's suspend hooks where installed.
      # Runs are serialised and act on the real lid state, so a bouncing lid
      # sensor on resume cannot leave the panel off with the lid open (see
      # the niri module for the history).
      umbriel-lid-switch = pkgs.writeShellScript "umbriel-lid-switch" ''
        exec 9>"''${XDG_RUNTIME_DIR:-/tmp}/umbriel-lid-switch.lock"
        ${pkgs.util-linux}/bin/flock 9
        state=$1
        for f in /proc/acpi/button/lid/*/state; do
          [ -r "$f" ] || continue
          if ${pkgs.gnugrep}/bin/grep -q closed "$f"; then state=close; else state=open; fi
          break
        done
        case "$state" in
          close)
            external=$(${umbriel} outputs --json | ${jq} \
              '[.[] | select(.name | test("^(eDP|LVDS|DSI)-") | not) | select(.enabled)] | length')
            [ "$external" = 0 ] && ${umbriel} msg dpms-off
            command -v lid-close-hook >/dev/null && lid-close-hook
            ;;
          open)
            ${umbriel} msg dpms-on
            command -v lid-open-hook >/dev/null && lid-open-hook
            ;;
        esac
        exit 0
      '';

      # Laptop: switch the built-in panel between 120 and 60 Hz until the
      # next session start. A runtime override, so the config file stays put.
      umbriel-refresh-cycle = pkgs.writeShellScriptBin "umbriel-refresh-cycle" ''
        out=eDP-1
        cur=$(${umbriel} outputs --json | ${jq} -r --arg o "$out" \
          '.[] | select(.name == $o) | .modes[] | select(.current) | .refresh_mhz / 1000 | round')
        case "$cur" in
          120) next=60 ;;
          *) next=120 ;;
        esac
        ${umbriel} config set "output.\"$out\".mode" "'2880x1800@$next'"
        ${pkgs.libnotify}/bin/notify-send -a umbriel -t 1500 -h string:x-canonical-private-synchronous:refresh \
          "Refresh rate" "$out: $next Hz"
      '';

      # Workstation: take both physical monitors off the desktop, or bring
      # them back. With the monitors off, windows move to any remaining
      # output, such as the VNC virtual output.
      #   umbriel-toggle-monitors [toggle|on|off]   (Mod+M toggles)
      # Also works over SSH, where WAYLAND_DISPLAY is unset: it then uses the
      # session's socket in XDG_RUNTIME_DIR. Fails while no session is
      # running, so wake-workstation can retry until the desktop is up.
      umbriel-toggle-monitors = pkgs.writeShellScriptBin "umbriel-toggle-monitors" ''
        set -eu
        if [ -z "''${UMBRIEL_SOCKET:-}" ] && [ -z "''${WAYLAND_DISPLAY:-}" ]; then
          for sock in "''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"/umbriel-*.sock; do
            [ -S "$sock" ] && export UMBRIEL_SOCKET="$sock" && break
          done
        fi
        action=''${1:-toggle}
        if [ "$action" = toggle ]; then
          on=$(${umbriel} outputs --json | ${jq} \
            '[.[] | select(.name == "HDMI-A-1" or .name == "DP-1") | select(.enabled)] | length')
          if [ "$on" -gt 0 ]; then action=off; else action=on; fi
        fi
        case $action in
          off) cmd=output-disable ;;
          on) cmd=output-enable ;;
          *) echo "usage: umbriel-toggle-monitors [toggle|on|off]" >&2; exit 2 ;;
        esac
        ${umbriel} msg $cmd HDMI-A-1
        ${umbriel} msg $cmd DP-1
      '';

      start-wallpaper = pkgs.writeShellScript "start-wallpaper" "exec ${lib.getExe pkgs.swaybg} -i ${../../../../assets/wallpapers/${osConfig.my.theme.wallpaper}} -m fill";

      noctalia = args: if isV5 then "noctalia msg ${args}" else null;

      once = action: {
        inherit action;
        repeat = false;
      };
      locked = action: {
        inherit action;
        allow_when_locked = true;
      };

      pipTitle = "^(Picture-in-Picture|Picture in picture)$";
      # Umbriel rules have no excludes, so browser rules skip PiP windows by
      # title. The title regex is re-checked when a title arrives later.
      notPip = "^(?!(Picture-in-Picture|Picture in picture)$).*";

      floatingPopup =
        {
          title,
          width ? 1111,
          height ? 650,
        }:
        {
          match.title = "^${title}$";
          default_floating = true;
          default_floating_size_px = { inherit width height; };
        };

      floating = match: {
        inherit match;
        default_floating = true;
      };

      workspaceNames = map toString (lib.range 1 9);

      keybinds = {
        # Apps
        "Mod+Return" = once "spawn launch-terminal";
        "Mod+Shift+Return" = once "spawn launch-terminal-plain";
        "Mod+Shift+Q" = once "window-close";
        "Mod+F" = once "window-toggle-fullscreen";
        "Mod+D" = once (
          if isV5 then
            "spawn ${noctalia "panel-toggle launcher"}"
          else
            "spawn noctalia-shell ipc call launcher toggle"
        );
        "Mod+O" = once (
          if isV5 then "spawn ${noctalia "panel-toggle clipboard"}" else "spawn clipboard-history"
        );
        "Mod+Shift+O" = once "spawn clipboard-clear";
        "Mod+W" = once (
          if isV5 then
            "spawn ${noctalia "panel-toggle wallpaper"}"
          else
            "spawn $HOME/.config/rofi/scripts/wallpaper-picker.sh"
        );
        "Mod+X" = once "column-toggle-tabbed";
        "Mod+V" = once "window-toggle-floating";
        "Mod+Shift+V" = once "window-focus-switch-floating";
        "Mod+E" = once "spawn ${terminal} --title yazi-float -e yazi-float";
        "Mod+I" = once "spawn ${terminal} --title btop-float -e btop";
        "Mod+B" = once "spawn ${terminal} --title bluetui-float -e bluetui";
        "Mod+A" =
          once "spawn ${terminal} --title opencode-ai -e ${pkgs.mise}/bin/mise exec -- opencode --model github-copilot/gpt-5-mini";
        "Mod+Shift+L" =
          (locked (if isV5 then "spawn ${noctalia "session lock"}" else "spawn swaylock -f"))
          // {
            repeat = false;
          };
        # Picture-in-Picture windows are pinned (on every workspace of their
        # output); this toggles the pin on the focused window.
        "Mod+P" = once "window-toggle-pinned";
        "Mod+G" = once "spawn toggle-thunderbird";
        "Mod+Tab" = once "overview-toggle";
        # Hand Super-shortcuts to the focused app (remote desktop, VMs).
        "Mod+Shift+Escape" = {
          action = "shortcuts-inhibit-toggle";
          allow_when_inhibited = true;
          repeat = false;
        };

        # Screenshots (v5 uses Noctalia; satty editing stays on the grim wrapper)
        "Print" = once (
          if isV5 then "spawn ${noctalia "screenshot-region"}" else "spawn screenshot --copy"
        );
        "Mod+Print" = once (
          if isV5 then "spawn ${noctalia "screenshot-fullscreen"}" else "spawn screenshot --save"
        );
        "Mod+Shift+Print" = once "spawn screenshot --edit";

        # Focus navigation (hjkl + arrows)
        "Mod+H" = "window-focus-left";
        "Mod+J" = "window-focus-or-workspace-down";
        "Mod+K" = "window-focus-or-workspace-up";
        "Mod+L" = "window-focus-right";
        "Mod+Left" = "window-focus-left";
        "Mod+Right" = "window-focus-right";
        "Mod+Up" = "window-focus-or-workspace-up";
        "Mod+Down" = "window-focus-or-workspace-down";
        "Mod+Comma" = "window-focus-left";
        "Mod+Period" = "window-focus-right";

        # Move columns/windows (hjkl + arrows)
        "Mod+Shift+H" = "column-move-left";
        "Mod+Shift+J" = "window-move-down";
        "Mod+Shift+K" = "window-move-up";
        "Mod+Shift+Left" = "column-move-left";
        "Mod+Shift+Right" = "column-move-right";
        "Mod+Shift+Up" = "window-move-up";
        "Mod+Shift+Down" = "window-move-down";
        "Mod+Shift+Comma" = "column-move-left";
        "Mod+Shift+Period" = "column-move-right";

        # Column layout
        "Mod+R" = "window-cycle-primary-extent";
        "Mod+Shift+F" = once "window-toggle-maximize";
        "Mod+BracketLeft" = "window-consume-or-expel-left";
        "Mod+BracketRight" = "window-consume-or-expel-right";

        # Resize (Mod+Ctrl)
        "Mod+Ctrl+H" = "window-modify-primary-extent -0.05";
        "Mod+Ctrl+L" = "window-modify-primary-extent +0.05";
        "Mod+Ctrl+J" = "window-modify-secondary-extent +0.05";
        "Mod+Ctrl+K" = "window-modify-secondary-extent -0.05";
        "Mod+Ctrl+Left" = "window-modify-primary-extent -0.05";
        "Mod+Ctrl+Right" = "window-modify-primary-extent +0.05";
        "Mod+Ctrl+Up" = "window-modify-secondary-extent -0.05";
        "Mod+Ctrl+Down" = "window-modify-secondary-extent +0.05";

        # Media keys
        "XF86AudioRaiseVolume" = locked "spawn ${lib.getExe pkgs.pamixer} -i 2";
        "XF86AudioLowerVolume" = locked "spawn ${lib.getExe pkgs.pamixer} -d 2";
        "XF86AudioPlay" = locked "spawn ${lib.getExe pkgs.playerctl} play-pause";
        "XF86AudioNext" = locked "spawn ${lib.getExe pkgs.playerctl} next";
        "XF86AudioPrev" = locked "spawn ${lib.getExe pkgs.playerctl} previous";
        "XF86AudioStop" = locked "spawn ${lib.getExe pkgs.playerctl} stop";

        # Mouse wheel workspace navigation
        "Mod+WheelDown" = {
          action = "workspace-next";
          cooldown_ms = 150;
        };
        "Mod+WheelUp" = {
          action = "workspace-previous";
          cooldown_ms = 150;
        };
      }
      # Named workspaces 1-9: Mod+N switches, Mod+Shift+N moves the window
      // lib.listToAttrs (
        lib.concatMap (n: [
          (lib.nameValuePair "Mod+${n}" "workspace-switch ${n}")
          (lib.nameValuePair "Mod+Shift+${n}" "window-move-to-workspace ${n}")
        ]) workspaceNames
      )
      # Laptop-only binds
      // lib.optionalAttrs (!isWorkstation) {
        "Mod+Shift+R" = once "spawn ${lib.getExe umbriel-refresh-cycle}";
        # Some firmware (Galaxy Book6 Pro) sends every brightness key press
        # twice at the same instant. The cooldown drops the duplicate.
        "XF86MonBrightnessUp" = (locked "spawn ${lib.getExe pkgs.brightnessctl} s +5%") // {
          cooldown_ms = 50;
        };
        "XF86MonBrightnessDown" = (locked "spawn ${lib.getExe pkgs.brightnessctl} s 5%-") // {
          cooldown_ms = 50;
        };
      }
      # Workstation-only binds
      // lib.optionalAttrs isWorkstation {
        "Mod+M" = once "spawn ${lib.getExe umbriel-toggle-monitors}";
        # Workspace 10 lives on the VNC virtual output (see wayvnc.nix).
        "Mod+0" = "workspace-switch 10";
        "Mod+Shift+0" = "window-move-to-workspace 10";
        # DDC/CI brightness for the external monitors
        "XF86MonBrightnessUp" = locked "spawn brightness-external --increase";
        "XF86MonBrightnessDown" = locked "spawn brightness-external --decrease";
      };

      windowRules = [
        # Rounded corners and no borders come from [appearance].

        # Don't steal focus on open (for LLM agents doing testing)
        {
          match.app_id = "^(chromium|kalk|firefox|zen(-beta)?|electron)$";
          default_focused = false;
        }

        # Browsers open maximised on workspace 1, except their PiP windows.
        # Zen and Brave are maximised to the screen edges (no gaps).
        {
          match.app_id = "^vivaldi";
          match.title = notPip;
          default_workspace = "1";
          default_maximize = true;
        }
        {
          match.app_id = "^zen(-beta)?$";
          match.title = notPip;
          default_workspace = "1";
          default_maximize_to_edges = true;
        }
        # Brave fills the screen on the current workspace. Its web apps
        # (brave-<id>-Default app-ids) are left alone.
        {
          match.app_id = "^brave-browser$";
          match.title = notPip;
          default_maximize_to_edges = true;
        }

        # Thunderbird: the startup instance opens unfocused, later ones float
        {
          match.app_id = "^(thunderbird|thunderbird-bin)$";
          match.at_startup = true;
          default_focused = false;
        }
        {
          match.app_id = "^(thunderbird|thunderbird-bin)$";
          default_floating = true;
          default_floating_size_px = {
            width = 1111;
            height = 650;
          };
        }

        # Picture-in-Picture: floating, bottom right, pinned so it stays on
        # every workspace of its output.
        {
          match.title = pipTitle;
          default_floating = true;
          default_maximize = false;
          default_maximize_to_edges = false;
          default_pinned = true;
          default_floating_size_px = {
            width = 480;
            height = 270;
          };
          default_position = {
            x = 100;
            y = 100;
            anchor = "bottom_right";
          };
        }

        # Floating popups (terminal TUIs, etc.)
        (floatingPopup { title = "yazi-float"; })
        (floatingPopup { title = "btop-float"; })
        (floatingPopup { title = "bluetui-float"; })
        (floatingPopup { title = "opencode-ai"; })
        (floatingPopup { title = "nmtui-popup"; })
        (floatingPopup { title = "wiremix-popup"; })
        (floatingPopup { title = "bluetui-popup"; })

        # FreeCAD dialogs, including Sketcher dimension dialogs
        (floating {
          app_id = "^(FreeCAD|freecad)$";
          title = "^(Preferences|Addon [Mm]anager|Insert (Angle|Datum|Diameter|Knot|Length|Radius|Weight)|Change Value)$";
        })

        # GNOME utilities and file managers float
        (floating { app_id = ''^org\.gnome\.Calculator$''; })
        (floating { app_id = ''^org\.gnome\.FileRoller$''; })
        (floating { app_id = ''^org\.gnome\.Nautilus$''; })
        (floating { app_id = ''^dev\.noctalia\.luciole$''; })

        # File chooser dialogs (browser/Electron GTK pickers and portal
        # pickers). After the browser rules so it overrides their maximize.
        # Portal pickers parented to a window attach to it instead.
        {
          match.title = "^(Open|Save|File Upload|Select|Choose|Upload|Export|Import)( .*)?$";
          default_floating = true;
          default_maximize = false;
          default_maximize_to_edges = false;
          default_floating_size_px = {
            width = 900;
            height = 600;
          };
        }
        {
          # Unpackaged Electron apps: dialogs fall back to the generic
          # "electron" app-id.
          match.app_id = [
            "^xdg-desktop-portal-(gtk|gnome)$"
            ''^dev\.noctalia\.luciole-chooser$''
            "^electron$"
          ];
          default_floating = true;
          default_maximize = false;
          default_maximize_to_edges = false;
          default_floating_size_px = {
            width = 900;
            height = 600;
          };
        }

        # Satty screenshot editor: a size that scales with the output
        {
          match.app_id = ''^com\.gabm\.satty$'';
          default_floating = true;
          default_floating_size = {
            width = 0.7;
            height = 0.7;
          };
        }

        {
          match.app_id = "^pavucontrol$";
          default_floating = true;
          default_floating_size_px = {
            width = 700;
            height = 450;
          };
        }

        # Misc floating
        (floating { app_id = "^SoundWireServer$"; })
        (floating { app_id = "^emulator64-crash-service$"; })
        {
          match.app_id = "^qemu-system-x86_64$";
          default_floating = true;
          default_floating_size_px = {
            width = 400;
            height = 800;
          };
        }
        (floating { app_id = "^Emulator$"; })
        (floating {
          title = [
            "^Android Emulator$"
            "^Emulator$"
            "^Extended controls$"
          ];
        })

        # Hide xwaylandvideobridge
        {
          match.app_id = "^xwaylandvideobridge$";
          opacity = 0.0;
          shadow = false;
        }

        # Umbriel's own dialogs (from its packaged config, which this replaces)
        {
          match.app_id = ''^dev\.noctalia\.UmbrielSharePicker$'';
          default_floating = true;
          default_floating_size_px = {
            width = 800;
            height = 600;
          };
        }
        {
          match.app_id = ''^dev\.noctalia\.UmbrielShortcuts$'';
          default_floating = true;
          default_floating_size_px = {
            width = 940;
            height = 640;
          };
        }
      ]
      ++ lib.optionals isV5 [
        {
          match.app_id = ''^dev\.noctalia\.Noctalia$'';
          default_floating = true;
          default_floating_size_px = {
            width = 1080;
            height = 920;
          };
        }
      ]
      # Workstation: the startup terminal goes to workspace 2
      ++ lib.optionals isWorkstation [
        {
          match.title = "^startup-work-terminal$";
          match.at_startup = true;
          default_workspace = "2";
          default_focused = false;
        }
      ];

      # Workstation: workspaces homed per monitor, 7-9 on demand, and 10 on
      # the VNC virtual output (only while it exists).
      # Laptop: 1-6 on the built-in panel, 7-9 on demand; external monitors
      # keep dynamic workspaces.
      outputs =
        if isWorkstation then
          {
            "HDMI-A-1" = {
              mode = "1920x1080@144";
              transform = "90";
              position = [
                0
                0
              ];
              workspaces = [
                "1"
                "3"
              ];
            };
            "DP-1" = {
              mode = "2560x1440@144";
              position = [
                1080
                0
              ];
              focus_at_startup = true;
              workspaces = [
                "2"
                "4"
                "5"
                "6"
              ];
            };
            "vnc" = {
              workspaces = [ "10" ];
            }
            // lib.optionalAttrs (osConfig.my ? wayvnc) { scale = osConfig.my.wayvnc.virtualOutputScale; };
          }
        else
          {
            "eDP-1" = {
              workspaces = map toString (lib.range 1 6);
            }
            // lib.optionalAttrs (laptopPanelMode != null) { mode = laptopPanelMode; }
            // lib.optionalAttrs (laptopPanelScale != null) { scale = laptopPanelScale; };
          };

      onDemandWorkspaces = map (n: {
        name = toString n;
        persistent = false;
      }) (lib.range 7 9);
    in
    {
      imports = [ inputs.umbriel.homeModules.default ];

      programs.umbriel = {
        enable = true;
        # The NixOS module already installs the package.
        package = null;

        settings = {
          general = {
            autostart = [
              "${start-wallpaper}"
              browser
            ]
            ++ lib.optional isWorkstation "${terminal} --title startup-work-terminal";
            mod_key = "Super";
            show_cheatsheet = false;
            # Only relevant on NVIDIA; Umbriel ignores it elsewhere.
            nvidia_sync_workaround = true;
            # X11 apps see the scaled laptop panel at its physical size
            # instead of being upscaled, so TigerVNC shows a 2880x1800
            # stream pixel for pixel. Needs a session restart.
            xwayland_native_resolution = !isWorkstation;
          };

          environment = {
            QT_QPA_PLATFORM = "wayland";
            SDL_VIDEODRIVER = "wayland";
            CLUTTER_BACKEND = "wayland";
            MOZ_ENABLE_WAYLAND = "1";
            ELECTRON_OZONE_PLATFORM_HINT = "auto";
            XCURSOR_SIZE = "24";
          };

          input = {
            keyboard = {
              layout = "no";
              options = "caps:escape";
              numlock_toggle = true;
            };
            touchpad = {
              tap = true;
              natural_scroll = true;
              disable_while_typing = true;
              # libinput's default (0.0) is too slow on the laptop touchpads;
              # a small step up keeps precise pointing but feels responsive.
              sensitivity = 0.15;
            };
            focus = {
              follows_mouse = "sloppy";
              # Hovering a partly visible column focuses it without scrolling.
              follows_mouse_max_scroll = 0.0;
            };
            cursor = {
              size = 24;
              hide_when_typing = true;
              # Move the pointer when focus moves to another output (VNC).
              follows_focus = true;
            };
          };

          layout = {
            mode = "scrolling";
            gap = 25;
            extent_presets = [
              0.33333
              0.5
              0.66667
              0.833335
              1.0
            ];
            scrolling = {
              default_extent_fraction = 0.5;
              center_focused = "on_overflow";
              center_underfull_strip = true;
            };
          };

          appearance = {
            corner_radius = 25;
            border_width = 0;
            prefer_no_csd = true;
            shadow = {
              enabled = true;
              softness = 50;
              offset_x = 0;
              offset_y = 5;
            };
          };

          events = lib.optionalAttrs (!isWorkstation) {
            lid_close = "${umbriel-lid-switch} close";
            lid_open = "${umbriel-lid-switch} open";
          };

          output = outputs;
          workspace = onDemandWorkspaces;
          inherit keybinds;
          window_rule = windowRules;
        };
      };

      home.packages =
        (with pkgs; [
          ddcutil
          bluez
          blueberry
        ])
        ++ lib.optional (!isWorkstation) umbriel-refresh-cycle
        ++ lib.optional isWorkstation umbriel-toggle-monitors;

      # GTK3 file choosers restore their last saved size, so pin it to match
      # the floating file-dialog window rule.
      dconf.settings."org/gtk/settings/file-chooser".window-size = lib.hm.gvariant.mkTuple [
        900
        600
      ];
    };
}
