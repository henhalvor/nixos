# Niri — scrollable tiling Wayland compositor (pure Nix config)
#
# Uses nix-wrapper-modules to bake all settings into a wrapped niri package.
# Config is defined entirely in Nix — no external KDL files needed.
# The `hostVariant` option selects host-specific outputs/workspaces.
#
# Two wrapped packages are built:
#   wrappedNiri             — laptop/default variant
#   wrappedNiri-workstation — workstation variant (multi-monitor outputs)
#
# Run standalone:  nix run .#wrappedNiri
# NixOS module:    self.nixosModules.niri  (auto-selects package by hostname)
{
  self,
  inputs,
  lib,
  ...
}:
let
  withVirtualOutputs = pkgs: pkgs.extend inputs.niri-virtual-outputs.overlays.default;

  mkNiriPackage =
    {
      pkgs,
      hostVariant ? "laptop",
      noctaliaVersion ? "v4",
      wallpaper ? ../../../../assets/wallpapers/atoms.png,
      laptopPanelMode ? null,
    }:
    inputs.wrapper-modules.wrappers.niri.wrap {
      inherit
        pkgs
        hostVariant
        noctaliaVersion
        wallpaper
        laptopPanelMode
        ;
      imports = [ self.wrapperModules.niriConfig ];
    };
in
{
  # ── Wrapper Module ─────────────────────────────────────────────────────
  # Composable settings module consumed by wrapper-modules.wrappers.niri.wrap
  flake.wrappers.niriConfig =
    {
      config,
      lib,
      pkgs,
      wlib,
      ...
    }:
    let
      isWorkstation = config.hostVariant == "workstation";

      # Workstation-only helper: toggle HDMI-A-1 / DP-1 on/off
      # Laptop helper: cycle the built-in panel 120 → 90 → 60 → 120 Hz.
      # 60/120 are native panel modes; 90 is a custom (CVT) mode that niri
      # generates. Temporary: a niri restart or config reload returns to the
      # startup mode (laptopPanelMode, or 120 when unset).
      niri-refresh-cycle = pkgs.writeShellScriptBin "niri-refresh-cycle" ''
        out=eDP-1
        res=2880x1800
        cur=$(niri msg --json outputs \
          | ${lib.getExe pkgs.jq} -r --arg o "$out" '.[$o].modes[.[$o].current_mode].refresh_rate / 1000 | round')
        case "$cur" in
          120) next=90;  niri msg output "$out" custom-mode "$res@90" ;;
          90)  next=60;  niri msg output "$out" mode "$res@60.000" ;;
          *)   next=120; niri msg output "$out" mode "$res@120.000" ;;
        esac
        ${pkgs.libnotify}/bin/notify-send -a niri -t 1500 -h string:x-canonical-private-synchronous:refresh \
          "Refresh rate" "$out: $next Hz"
      '';

      # Lid switch. Niri only turns the laptop panel off on lid close when an
      # external monitor is connected (should_disable_laptop_panels in
      # niri's tty backend); alone, the panel stays lit behind the lid. So
      # power the monitors off ourselves when no external output is on.
      # Then run the swayidle module's suspend hooks, where installed.
      #
      # The lid sensor can bounce on resume (closed/opened twice within a
      # second, 2026-12-02). Niri spawns one script per event and they run
      # concurrently, so a slow "close" could finish after the "open" and
      # leave the panel off and a lid-suspend timer armed with the lid open.
      # Runs are therefore serialised with a lock, and each acts on the real
      # lid state rather than the event that spawned it: the last run always
      # sees the final state. $1 is only a fallback when ACPI has no lid.
      niri-lid-switch = pkgs.writeShellScript "niri-lid-switch" ''
        exec 9>"''${XDG_RUNTIME_DIR:-/tmp}/niri-lid-switch.lock"
        ${pkgs.util-linux}/bin/flock 9
        state=$1
        for f in /proc/acpi/button/lid/*/state; do
          [ -r "$f" ] || continue
          if ${pkgs.gnugrep}/bin/grep -q closed "$f"; then state=close; else state=open; fi
          break
        done
        case "$state" in
          close)
            external=$(niri msg --json outputs | ${lib.getExe pkgs.jq} \
              '[to_entries[] | select(.key | test("^(eDP|LVDS|DSI)-") | not)
                | select(.value.current_mode != null)] | length')
            [ "$external" = 0 ] && niri msg action power-off-monitors
            command -v lid-close-hook >/dev/null && lid-close-hook
            ;;
          open)
            niri msg action power-on-monitors
            command -v lid-open-hook >/dev/null && lid-open-hook
            ;;
        esac
        exit 0
      '';

      niri-toggle-monitors = pkgs.writeShellScriptBin "niri-toggle-monitors" ''
        DEBUG_FILE="/tmp/niri-monitor-toggle.log"
        echo "=== Monitor Toggle Debug $(date) ===" >> "$DEBUG_FILE"

        outputs_json=$(niri msg --json outputs)

        get_output_enabled() {
          printf '%s' "$outputs_json" | ${pkgs.jq}/bin/jq -r --arg name "$1" '
            if type == "array" then
              any(.[]; (.name // .connector // .output // "") == $name and .current_mode != null)
            else
              .[$name].current_mode != null
            end
          '
        }

        hdmi_on=$(get_output_enabled "HDMI-A-1")
        dp_on=$(get_output_enabled "DP-1")

        echo "HDMI-A-1 enabled: $hdmi_on" >> "$DEBUG_FILE"
        echo "DP-1 enabled: $dp_on" >> "$DEBUG_FILE"

        if [[ "$hdmi_on" == "true" || "$dp_on" == "true" ]]; then
          echo "Turning monitors OFF" >> "$DEBUG_FILE"
          niri msg output HDMI-A-1 off >> "$DEBUG_FILE" 2>&1
          niri msg output DP-1 off >> "$DEBUG_FILE" 2>&1
        else
          echo "Turning monitors ON" >> "$DEBUG_FILE"
          niri msg output HDMI-A-1 on >> "$DEBUG_FILE" 2>&1
          niri msg output DP-1 on >> "$DEBUG_FILE" 2>&1
          sleep 2
        fi
        echo "=== End Debug ===" >> "$DEBUG_FILE"
      '';

      # Workstation-only helper: DDC/CI brightness for external monitors
      niri-brightness-external = pkgs.writeShellScriptBin "niri-brightness-external" ''
        VCP_BRIGHTNESS=10
        STEP=10
        ASUS_BUS=3
        SAMSUNG_BUS=4

        get_brightness() {
          local bus=$1
          ${pkgs.ddcutil}/bin/ddcutil --bus="$bus" getvcp "$VCP_BRIGHTNESS" 2>/dev/null \
            | grep -oP 'current value =\s+\K\d+'
          sleep 0.05
        }
        set_brightness() {
          local bus=$1 value=$2
          ${pkgs.ddcutil}/bin/ddcutil --bus="$bus" setvcp "$VCP_BRIGHTNESS" "$value" 2>/dev/null
          sleep 0.1
        }
        increase_brightness() {
          local bus=$1 current
          current=$(get_brightness "$bus")
          if [[ -n "$current" ]]; then
            local new=$((current + STEP))
            [[ $new -gt 100 ]] && new=100
            set_brightness "$bus" "$new"
          fi
        }
        decrease_brightness() {
          local bus=$1 current
          current=$(get_brightness "$bus")
          if [[ -n "$current" ]]; then
            local new=$((current - STEP))
            [[ $new -lt 0 ]] && new=0
            set_brightness "$bus" "$new"
          fi
        }
        case "$1" in
          --increase|up)
            increase_brightness "$ASUS_BUS" &
            increase_brightness "$SAMSUNG_BUS" &
            wait ;;
          --decrease|down)
            decrease_brightness "$ASUS_BUS" &
            decrease_brightness "$SAMSUNG_BUS" &
            wait ;;
          *) echo "Usage: $0 {--increase|--decrease}"; exit 1 ;;
        esac
      '';

      # Picture-in-Picture follows the focused workspace. Niri has no sticky
      # windows (niri#932), so move the PiP window whenever a workspace gets
      # focus. Talks to the socket directly because the CLI parses numeric
      # references as workspace *indices*; the JSON API takes the workspace
      # id, which also works across outputs.
      pipTitle = "^Picture-in-Picture$";
      pipApps = "^(zen(-beta)?|firefox)$";
      pipHelpers = ''
        pip_ids() { # prints "window-id workspace-id" per PiP window
          niri msg -j windows | ${lib.getExe pkgs.jq} -r --arg t '${pipTitle}' --arg a '${pipApps}' \
            '.[] | select((.title // "" | test($t)) and (.app_id // "" | test($a))) | "\(.id) \(.workspace_id)"'
        }
        pip_move() { # window-id workspace-id
          printf '{"Action":{"MoveWindowToWorkspace":{"window_id":%s,"reference":{"Id":%s},"focus":false}}}\n' "$1" "$2" \
            | ${lib.getExe pkgs.socat} -t 2 - "UNIX-CONNECT:$NIRI_SOCKET" >/dev/null
        }
      '';

      niri-pip-follow = pkgs.writeShellScriptBin "niri-pip-follow" ''
        ${pipHelpers}
        niri msg -j event-stream \
          | ${lib.getExe pkgs.jq} --unbuffered -r '
              (.WorkspaceActivated | select(.focused) | .id),
              (.WorkspacesChanged.workspaces[]? | select(.is_focused) | .id)' \
          | while read -r ws; do
              pip_ids | while read -r win cur; do
                [ "$cur" = "$ws" ] || pip_move "$win" "$ws"
              done
            done
      '';

      # Manual fallback: pull the PiP window to the focused workspace.
      niri-pull-pip = pkgs.writeShellScriptBin "niri-pull-pip" ''
        ${pipHelpers}
        ws=$(niri msg -j workspaces | ${lib.getExe pkgs.jq} '.[] | select(.is_focused) | .id')
        pip_ids | while read -r win _; do pip_move "$win" "$ws"; done
      '';

      # Wallpaper launcher (spawn-at-startup)
      start-wallpaper = pkgs.writeShellScriptBin "start-wallpaper" "${lib.getExe pkgs.swaybg} -i ${config.wallpaper} -m fill";

      # Helper to create a floating-popup window-rule for a given title
      mkFloatingPopup =
        {
          title,
          width ? 1111,
          height ? 650,
        }:
        {
          matches = [ { title = "^${title}$"; } ];
          open-floating = true;
          default-column-width = {
            fixed = width;
          };
          default-window-height = {
            fixed = height;
          };
        };
    in
    {
      imports = [ wlib.wrapperModules.niri ];

      options = {
        terminal = lib.mkOption {
          type = lib.types.str;
          default = lib.getExe pkgs.kitty;
          description = "Terminal emulator executable path";
        };
        browser = lib.mkOption {
          type = lib.types.str;
          default = "zen-beta";
          description = "Web browser command";
        };
        hostVariant = lib.mkOption {
          type = lib.types.enum [
            "laptop"
            "workstation"
          ];
          default = "laptop";
          description = "Host variant — selects outputs, workspace-to-output mappings, and extra binds";
        };
        noctaliaVersion = lib.mkOption {
          type = lib.types.enum [
            "v4"
            "v5"
          ];
          default = "v4";
          description = "Noctalia IPC version used by compositor bindings";
        };
        wallpaper = lib.mkOption {
          type = lib.types.path;
          default = ../../../../assets/wallpapers/atoms.png;
          description = "Wallpaper image path";
        };
        laptopPanelMode = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "2880x1800@60.000";
          description = "Startup mode for the built-in panel (eDP-1) on laptops. null lets niri pick the highest refresh rate";
        };
      };

      config = {
        v2-settings = true;

        settings = {
          # ── Input ──────────────────────────────────────────────────────
          input = {
            mod-key = "Super";
            mod-key-nested = "Alt";
            workspace-auto-back-and-forth = _: { };
            # Move the pointer when the remote session focuses workspace 10.
            warp-mouse-to-focus = _: {
              props.mode = "center-xy";
            };
            focus-follows-mouse = _: {
              props.max-scroll-amount = "0%";
            };

            keyboard = {
              xkb = {
                layout = "no";
                options = "caps:escape";
              };
              numlock = _: { };
            };

            touchpad = {
              tap = _: { };
              natural-scroll = _: { };
              dwt = _: { };
            };
          };

          # ── Layout ─────────────────────────────────────────────────────
          layout = {
            gaps = 25;
            center-focused-column = "on-overflow";
            always-center-single-column = _: { };
            default-column-width = {
              proportion = 0.5;
            };
            preset-column-widths = [
              { proportion = 0.33333; }
              { proportion = 0.5; }
              { proportion = 0.66667; }
              { proportion = 0.833335; }
              { proportion = 1.0; }
            ];
            background-color = "transparent";

            focus-ring.off = _: { };

            border = {
              off = _: { };
              width = 0;
            };

            shadow = {
              on = _: { };
              draw-behind-window = true;
              softness = 50;
              spread = 5;
              offset = _: {
                props = {
                  x = 0;
                  y = 5;
                };
              };
              color = "#00000070";
            };

            tab-indicator.off = _: { };
          };

          # ── Global settings ────────────────────────────────────────────
          prefer-no-csd = _: { };
          clipboard.disable-primary = _: { };

          cursor = {
            xcursor-size = 24;
            hide-when-typing = _: { };
          };

          overview.zoom = 0.25;

          hotkey-overlay = {
            skip-at-startup = _: { };
            hide-not-bound = _: { };
          };

          screenshot-path = "~/Pictures/Screenshots/Screenshot from %Y-%m-%d %H-%M-%S.png";

          environment = {
            QT_QPA_PLATFORM = "wayland";
            SDL_VIDEODRIVER = "wayland";
            CLUTTER_BACKEND = "wayland";
            XDG_SESSION_TYPE = "wayland";
            MOZ_ENABLE_WAYLAND = "1";
            XCURSOR_SIZE = "24";
          };

          xwayland-satellite.path = lib.getExe pkgs.xwayland-satellite;

          # ── Spawn at startup ───────────────────────────────────────────
          spawn-at-startup = [
            (lib.getExe start-wallpaper)
            (lib.getExe niri-pip-follow)
            config.browser
            "gmail"
          ]
          ++ lib.optionals isWorkstation [
            [
              config.terminal
              "--title"
              "startup-work-terminal"
            ]
          ];

          # ── Binds ──────────────────────────────────────────────────────
          binds = {
            # App launchers
            "Mod+Return" = _: {
              props.repeat = false;
              content.spawn-sh = "launch-terminal";
            };
            "Mod+Shift+Return" = _: {
              props.repeat = false;
              content.spawn-sh = "launch-terminal-plain";
            };
            "Mod+Shift+Q" = _: {
              props.repeat = false;
              content.close-window = _: { };
            };
            "Mod+F" = _: {
              props.repeat = false;
              content.fullscreen-window = _: { };
            };
            "Mod+D" = _: {
              props.repeat = false;
              content.spawn =
                if config.noctaliaVersion == "v5" then
                  [
                    "noctalia"
                    "msg"
                    "panel-toggle"
                    "launcher"
                  ]
                else
                  [
                    "noctalia-shell"
                    "ipc"
                    "call"
                    "launcher"
                    "toggle"
                  ];
            };
            "Mod+O" = _: {
              props.repeat = false;
              content.spawn =
                if config.noctaliaVersion == "v5" then
                  [
                    "noctalia"
                    "msg"
                    "panel-toggle"
                    "clipboard"
                  ]
                else
                  "clipboard-history";
            };
            "Mod+Shift+O" = _: {
              props.repeat = false;
              content.spawn = "clipboard-clear";
            };
            "Mod+W" = _: {
              props.repeat = false;
              content.spawn-sh =
                if config.noctaliaVersion == "v5" then
                  "noctalia msg panel-toggle wallpaper"
                else
                  "$HOME/.config/rofi/scripts/wallpaper-picker.sh";
            };
            "Mod+X" = _: {
              props.repeat = false;
              content.toggle-column-tabbed-display = _: { };
            };
            "Mod+V" = _: {
              props.repeat = false;
              content.toggle-window-floating = _: { };
            };
            "Mod+Shift+V" = _: {
              props.repeat = false;
              content.switch-focus-between-floating-and-tiling = _: { };
            };
            "Mod+E" = _: {
              props.repeat = false;
              content.spawn-sh = "${config.terminal} --title yazi-float -e yazi-float";
            };
            "Mod+I" = _: {
              props.repeat = false;
              content.spawn-sh = "${config.terminal} --title btop-float -e btop";
            };
            "Mod+B" = _: {
              props.repeat = false;
              content.spawn-sh = "${config.terminal} --title bluetui-float -e bluetui";
            };
            "Mod+A" = _: {
              props.repeat = false;
              content.spawn-sh = "${config.terminal} --title opencode-ai -e ${pkgs.mise}/bin/mise exec -- opencode --model github-copilot/gpt-5-mini";
            };
            "Mod+Shift+L" = _: {
              props = {
                allow-when-locked = true;
                repeat = false;
              };
              content.spawn =
                if config.noctaliaVersion == "v5" then
                  [
                    "noctalia"
                    "msg"
                    "session"
                    "lock"
                  ]
                else
                  [
                    "swaylock"
                    "-f"
                  ];
            };
            "Mod+P" = _: {
              props.repeat = false;
              content.spawn = lib.getExe niri-pull-pip;
            };
            "Mod+G" = _: {
              props.repeat = false;
              content.spawn-sh = "toggle-thunderbird";
            };

            # Screenshots (v5 uses Noctalia; satty editing stays on the grim wrapper)
            "Print" = _: {
              props.repeat = false;
              content.spawn =
                if config.noctaliaVersion == "v5" then
                  [
                    "noctalia"
                    "msg"
                    "screenshot-region"
                  ]
                else
                  [
                    "screenshot"
                    "--copy"
                  ];
            };
            "Mod+Print" = _: {
              props.repeat = false;
              content.spawn =
                if config.noctaliaVersion == "v5" then
                  [
                    "noctalia"
                    "msg"
                    "screenshot-fullscreen"
                  ]
                else
                  [
                    "screenshot"
                    "--save"
                  ];
            };
            "Mod+Shift+Print" = _: {
              props.repeat = false;
              content.spawn = [
                "screenshot"
                "--edit"
              ];
            };

            # Focus navigation (hjkl + arrows)
            "Mod+H".focus-column-left = _: { };
            "Mod+J".focus-window-or-workspace-down = _: { };
            "Mod+K".focus-window-or-workspace-up = _: { };
            "Mod+L".focus-column-right = _: { };
            "Mod+Left".focus-column-left = _: { };
            "Mod+Right".focus-column-right = _: { };
            "Mod+Up".focus-window-or-workspace-up = _: { };
            "Mod+Down".focus-window-or-workspace-down = _: { };
            "Mod+Comma".focus-column-left = _: { };
            "Mod+Period".focus-column-right = _: { };

            # Workspace focus
            "Mod+1".focus-workspace = "1";
            "Mod+2".focus-workspace = "2";
            "Mod+3".focus-workspace = "3";
            "Mod+4".focus-workspace = "4";
            "Mod+5".focus-workspace = "5";
            "Mod+6".focus-workspace = "6";
            "Mod+7".focus-workspace = "7";
            "Mod+8".focus-workspace = "8";
            "Mod+9".focus-workspace = "9";
            "Mod+0".focus-workspace = "10";

            # Move window to workspace
            "Mod+Shift+1".move-window-to-workspace = "1";
            "Mod+Shift+2".move-window-to-workspace = "2";
            "Mod+Shift+3".move-window-to-workspace = "3";
            "Mod+Shift+4".move-window-to-workspace = "4";
            "Mod+Shift+5".move-window-to-workspace = "5";
            "Mod+Shift+6".move-window-to-workspace = "6";
            "Mod+Shift+7".move-window-to-workspace = "7";
            "Mod+Shift+8".move-window-to-workspace = "8";
            "Mod+Shift+9".move-window-to-workspace = "9";
            "Mod+Shift+0".move-window-to-workspace = "10";

            # Move columns/windows (hjkl + arrows)
            "Mod+Shift+H".move-column-left = _: { };
            "Mod+Shift+J".move-window-down = _: { };
            "Mod+Shift+K".move-window-up = _: { };
            "Mod+Shift+Left".move-column-left = _: { };
            "Mod+Shift+Right".move-column-right = _: { };
            "Mod+Shift+Up".move-window-up = _: { };
            "Mod+Shift+Down".move-window-down = _: { };
            "Mod+Shift+Comma".move-column-left = _: { };
            "Mod+Shift+Period".move-column-right = _: { };

            # Column layout
            "Mod+R".switch-preset-column-width = _: { };
            "Mod+Shift+F".maximize-column = _: { };
            "Mod+BracketLeft".consume-or-expel-window-left = _: { };
            "Mod+BracketRight".consume-or-expel-window-right = _: { };

            # Resize (Mod+Ctrl)
            "Mod+Ctrl+H".set-column-width = "-5%";
            "Mod+Ctrl+L".set-column-width = "+5%";
            "Mod+Ctrl+J".set-window-height = "+5%";
            "Mod+Ctrl+K".set-window-height = "-5%";
            "Mod+Ctrl+Left".set-column-width = "-5%";
            "Mod+Ctrl+Right".set-column-width = "+5%";
            "Mod+Ctrl+Up".set-window-height = "-5%";
            "Mod+Ctrl+Down".set-window-height = "+5%";

            # Media keys
            "XF86AudioRaiseVolume" = _: {
              props.allow-when-locked = true;
              content.spawn-sh = "${lib.getExe pkgs.pamixer} -i 2";
            };
            "XF86AudioLowerVolume" = _: {
              props.allow-when-locked = true;
              content.spawn-sh = "${lib.getExe pkgs.pamixer} -d 2";
            };
            "XF86AudioPlay" = _: {
              props.allow-when-locked = true;
              content.spawn-sh = "${lib.getExe pkgs.playerctl} play-pause";
            };
            "XF86AudioNext" = _: {
              props.allow-when-locked = true;
              content.spawn-sh = "${lib.getExe pkgs.playerctl} next";
            };
            "XF86AudioPrev" = _: {
              props.allow-when-locked = true;
              content.spawn-sh = "${lib.getExe pkgs.playerctl} previous";
            };
            "XF86AudioStop" = _: {
              props.allow-when-locked = true;
              content.spawn-sh = "${lib.getExe pkgs.playerctl} stop";
            };

            # Laptop brightness (overridden on workstation)
            # Some firmware (Galaxy Book6 Pro) sends every brightness key press
            # twice from the ACPI "Video Bus" device at the same instant. The
            # cooldown drops the duplicate so one press = one step.
            "XF86MonBrightnessUp" = _: {
              props = {
                allow-when-locked = true;
                cooldown-ms = 50;
              };
              content.spawn = [
                "${lib.getExe pkgs.brightnessctl}"
                "s"
                "+5%"
              ];
            };
            "XF86MonBrightnessDown" = _: {
              props = {
                allow-when-locked = true;
                cooldown-ms = 50;
              };
              content.spawn = [
                "${lib.getExe pkgs.brightnessctl}"
                "s"
                "5%-"
              ];
            };

            # Mouse wheel workspace navigation
            "Mod+WheelScrollDown" = _: {
              props.cooldown-ms = 150;
              content.focus-workspace-down = _: { };
            };
            "Mod+WheelScrollUp" = _: {
              props.cooldown-ms = 150;
              content.focus-workspace-up = _: { };
            };
          }
          # Laptop-only binds
          // lib.optionalAttrs (!isWorkstation) {
            "Mod+Shift+R" = _: {
              props.repeat = false;
              content.spawn = lib.getExe niri-refresh-cycle;
            };
          }
          # Workstation-only binds
          // lib.optionalAttrs isWorkstation {
            "Mod+M" = _: {
              props.repeat = false;
              content.spawn = lib.getExe niri-toggle-monitors;
            };
            # Override laptop brightness with DDC/CI external-monitor control
            "XF86MonBrightnessUp" = _: {
              props.allow-when-locked = true;
              content.spawn = [
                (lib.getExe niri-brightness-external)
                "--increase"
              ];
            };
            "XF86MonBrightnessDown" = _: {
              props.allow-when-locked = true;
              content.spawn = [
                (lib.getExe niri-brightness-external)
                "--decrease"
              ];
            };
          };

          # ── Window Rules ───────────────────────────────────────────────
          window-rules = [
            # Prevent auto focusing on window open (for llm agents doing testing)
            {
              matches = [ { app-id = "^(chromium|kalk|firefox|zen(-beta)?|electron)$"; } ];
              open-focused = false;
            }

            # Global: rounded corners
            {
              geometry-corner-radius = 25;
              clip-to-geometry = true;
            }

            # Browsers open maximised on workspace 1 (but not their PiP
            # windows, which share the app-id and open on the current workspace).
            # Zen and Brave are maximised to the screen edges: no gaps, unlike
            # open-maximized, which only makes the column full width.
            {
              matches = [ { app-id = "vivaldi"; } ];
              excludes = [ { title = pipTitle; } ];
              open-on-workspace = "1";
              open-maximized = true;
            }
            {
              matches = [ { app-id = "^zen(-beta)?$"; } ];
              excludes = [ { title = pipTitle; } ];
              open-on-workspace = "1";
              open-maximized-to-edges = true;
            }
            # Brave fills the screen, on the current workspace. Its web apps
            # (brave-<id>-Default app-ids) and PiP windows are left alone.
            {
              matches = [ { app-id = "^brave-browser$"; } ];
              excludes = [ { title = pipTitle; } ];
              open-maximized-to-edges = true;
            }

            # Thunderbird — startup instance opens unfocused
            {
              matches = [
                {
                  at-startup = true;
                  app-id = "^(thunderbird|thunderbird-bin)$";
                }
              ];
              open-focused = false;
            }
            # Thunderbird — subsequent instances float
            {
              matches = [ { app-id = "^(thunderbird|thunderbird-bin)$"; } ];
              open-floating = true;
              default-column-width = {
                fixed = 1111;
              };
              default-window-height = {
                fixed = 650;
              };
            }

            # Picture-in-Picture (follows the focused workspace via niri-pip-follow)
            {
              matches = [ { title = pipTitle; } ];
              open-floating = true;
              default-column-width = {
                fixed = 480;
              };
              default-window-height = {
                fixed = 270;
              };
              default-floating-position = _: {
                props = {
                  x = 100;
                  y = 100;
                  relative-to = "bottom-right";
                };
              };
            }

            # Floating popups (terminal TUIs, etc.)
            (mkFloatingPopup { title = "yazi-float"; })
            (mkFloatingPopup { title = "btop-float"; })
            (mkFloatingPopup { title = "bluetui-float"; })
            (mkFloatingPopup { title = "opencode-ai"; })
            (mkFloatingPopup { title = "nmtui-popup"; })
            (mkFloatingPopup { title = "wiremix-popup"; })
            (mkFloatingPopup { title = "bluetui-popup"; })

            # FreeCAD dialogs. Parented dialogs normally auto-float in Niri;
            # this also covers Sketcher dimension dialogs explicitly.
            {
              matches = [
                {
                  app-id = "^(FreeCAD|freecad)$";
                  title = "^(Preferences|Addon [Mm]anager|Insert (Angle|Datum|Diameter|Knot|Length|Radius|Weight)|Change Value)$";
                }
              ];
              open-floating = true;
            }

            # GNOME utilities float
            {
              matches = [ { app-id = ''^org\.gnome\.Calculator$''; } ];
              open-floating = true;
            }
            {
              matches = [ { app-id = ''^org\.gnome\.FileRoller$''; } ];
              open-floating = true;
            }
            {
              matches = [ { app-id = ''^org\.gnome\.Nautilus$''; } ];
              open-floating = true;
            }
            {
              matches = [ { app-id = ''^dev\.noctalia\.luciole$''; } ];
              open-floating = true;
            }

            # File chooser dialogs (browser/Electron GTK pickers and portal pickers).
            # Must come after the browser rules to override their open-maximized.
            # Sized to fit the 1080px-wide portrait monitor.
            {
              matches = [
                { title = "^(Open|Save|File Upload|Select|Choose|Upload|Export|Import)( .*)?$"; }
                { app-id = "^xdg-desktop-portal-(gtk|gnome)$"; }
                { app-id = ''^dev\.noctalia\.luciole-chooser$''; }
                # Unpackaged Electron apps: the main window sets its own app-id,
                # dialogs fall back to the generic "electron" one.
                { app-id = "^electron$"; }
              ];
              open-floating = true;
              open-maximized = false;
              open-maximized-to-edges = false;
              default-column-width = {
                fixed = 900;
              };
              default-window-height = {
                fixed = 600;
              };
            }

            # Satty screenshot editor: sizes itself to the capture, so give it
            # a usable default that scales with the output (portrait or landscape)
            {
              matches = [ { app-id = ''^com\.gabm\.satty$''; } ];
              open-floating = true;
              default-column-width = {
                proportion = 0.7;
              };
              default-window-height = {
                proportion = 0.7;
              };
            }

            # Pavucontrol
            {
              matches = [ { app-id = "^pavucontrol$"; } ];
              open-floating = true;
              default-column-width = {
                fixed = 700;
              };
              default-window-height = {
                fixed = 450;
              };
            }

            # Misc floating
            {
              matches = [ { app-id = "^SoundWireServer$"; } ];
              open-floating = true;
            }
            {
              matches = [ { app-id = "^emulator64-crash-service$"; } ];
              open-floating = true;
            }
            {
              matches = [ { app-id = "^qemu-system-x86_64$"; } ];
              open-floating = true;
              default-column-width = {
                fixed = 400;
              };
              default-window-height = {
                fixed = 800;
              };
            }
            {
              matches = [ { app-id = "^Emulator$"; } ];
              open-floating = true;
            }
            {
              matches = [ { title = "^Android Emulator$"; } ];
              open-floating = true;
            }
            {
              matches = [ { title = "^Emulator$"; } ];
              open-floating = true;
            }
            {
              matches = [ { title = "^Extended controls$"; } ];
              open-floating = true;
            }

            # Hide xwaylandvideobridge
            {
              matches = [ { app-id = "^xwaylandvideobridge$"; } ];
              opacity = 0.0;
              min-width = 1;
              max-width = 1;
              min-height = 1;
              max-height = 1;
              focus-ring.off = _: { };
              shadow.off = _: { };
            }
          ]
          ++ lib.optionals (config.noctaliaVersion == "v5") [
            {
              matches = [ { app-id = ''^dev\.noctalia\.Noctalia$''; } ];
              open-floating = true;
              default-column-width = {
                fixed = 1080;
              };
              default-window-height = {
                fixed = 920;
              };
            }
          ]
          # Workstation: startup terminal goes to workspace 2
          ++ lib.optionals isWorkstation [
            {
              matches = [
                {
                  at-startup = true;
                  title = "^startup-work-terminal$";
                }
              ];
              open-on-workspace = "2";
              open-focused = false;
            }
          ];

          # ── Lid switch (laptops) ───────────────────────────────────────
          # Panel off on close (see niri-lid-switch), plus the suspend hooks
          # from the swayidle module on hosts that set
          # `my.swayidle.lidSuspendDelay`.
          switch-events = {
            # Niri 25.11 switch events accept `spawn` only (no `spawn-sh`).
            lid-close.spawn = [ "${niri-lid-switch}" "close" ];
            lid-open.spawn = [ "${niri-lid-switch}" "open" ];
          };

          # ── Workspaces ─────────────────────────────────────────────────
          workspaces =
            if isWorkstation then
              {
                # Workstation: assign workspaces to outputs
                "1" = {
                  open-on-output = "HDMI-A-1";
                };
                "2" = {
                  open-on-output = "DP-1";
                };
                "3" = {
                  open-on-output = "HDMI-A-1";
                };
                "4" = {
                  open-on-output = "DP-1";
                };
                "5" = {
                  open-on-output = "DP-1";
                };
                "6" = {
                  open-on-output = "DP-1";
                };
                "7" = _: { };
                "8" = _: { };
                "9" = _: { };
                "10" = {
                  open-on-output = "sunshine";
                };
              }
            else
              {
                # Laptop: workspaces 1-6. Nix sorts attribute names as text,
                # so adding "10" here would put it between "1" and "2".
                "1" = _: { };
                "2" = _: { };
                "3" = _: { };
                "4" = _: { };
                "5" = _: { };
                "6" = _: { };
              };

          # ── Outputs ────────────────────────────────────────────────────
          outputs =
            lib.optionalAttrs (!isWorkstation && config.laptopPanelMode != null) {
              "eDP-1".mode = config.laptopPanelMode;
            }
            // lib.optionalAttrs isWorkstation {
            "HDMI-A-1" = {
              mode = "1920x1080";
              scale = 1;
              transform = "90";
              position = _: {
                props = {
                  x = 0;
                  y = 0;
                };
              };
            };
            "DP-1" = {
              mode = "2560x1440";
              scale = 1;
              position = _: {
                props = {
                  x = 1080;
                  y = 0;
                };
              };
              focus-at-startup = _: { };
            };
            "sunshine" = {
              create-virtual = _: { };
              # Native resolution of the Galaxy Tab S10 Ultra, so Moonlight
              # doesn't upscale the stream. Scale keeps ~1080p logical space.
              mode = "2960x1848@60.000";
              scale = 1.75;
              # Sunshine's absolute pointer mapping ignores the output offset
              # and mixes logical/pixel sizes, so the cursor only covers the
              # whole stream when this output sits at the origin. With the
              # physical monitors enabled, niri resolves the overlap with
              # HDMI-A-1 by auto-placing this output to the right.
              position = _: {
                props = {
                  x = 0;
                  y = 0;
                };
              };
            };
          };
        };
      };
    };

  # ── NixOS Module ─────────────────────────────────────────────────────
  # Enables niri as a session and selects the correct wrapped package.
  flake.nixosModules.niri =
    {
      pkgs,
      config,
      lib,
      ...
    }:
    let
      hostname = config.networking.hostName;
      niriPkgs = if hostname == "workstation" then withVirtualOutputs pkgs else pkgs;
      niriPkg = mkNiriPackage {
        pkgs = niriPkgs;
        hostVariant = if hostname == "workstation" then "workstation" else "laptop";
        noctaliaVersion = config.my.noctalia.version or "v4";
        wallpaper = ../../../../assets/wallpapers/${config.my.theme.wallpaper};
        inherit (config.my.niri) laptopPanelMode;
      };
    in
    {
      options.my.niri.laptopPanelMode = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "2880x1800@60.000";
        description = "Startup mode for the laptop's built-in panel (eDP-1). null lets niri pick the highest refresh rate";
      };

      config = {
        programs.niri = {
          enable = true;
          package = niriPkg;
        };

        security.pam.services.swaylock = { };
        security.polkit.enable = true;
        programs.light.enable = true;

        home-manager.sharedModules = [ self.homeModules.niri ];
      };
    };

  # ── Home Manager Module ──────────────────────────────────────────────
  # Auxiliary packages needed at runtime alongside niri.
  # (brightnessctl, pamixer, playerctl are already in desktopCommon)
  flake.homeModules.niri =
    { pkgs, lib, ... }:
    {
      home.packages = with pkgs; [
        ddcutil
        bluez
        blueberry
      ];

      # GTK3 file choosers restore their last saved size and ignore niri's
      # default size, so pin it to match the floating file-dialog window rule.
      dconf.settings."org/gtk/settings/file-chooser".window-size = lib.hm.gvariant.mkTuple [
        900
        600
      ];
    };

  # ── Wrapped Packages ─────────────────────────────────────────────────
  perSystem =
    { pkgs, ... }:
    {
      packages.wrappedNiri = mkNiriPackage { inherit pkgs; };
      packages.wrappedNiri-workstation = mkNiriPackage {
        pkgs = withVirtualOutputs pkgs;
        hostVariant = "workstation";
      };
    };
}
