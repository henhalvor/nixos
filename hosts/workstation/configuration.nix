# Workstation — system configuration
# Source: systems/workstation/configuration.nix + hosts/workstation.nix
{
  self,
  inputs,
  ...
}:
{
  flake.nixosModules.workstationConfig =
    {
      pkgs,
      config,
      lib,
      ...
    }:
    {
      imports = [
        # Hardware
        self.nixosModules.workstationHardware

        # Core
        self.nixosModules.base
        self.nixosModules.secureBoot
        self.nixosModules.networking
        self.nixosModules.firewall
        inputs.home-manager.nixosModules.home-manager

        # Theme (Phase 2)
        inputs.stylix.nixosModules.stylix
        self.nixosModules.stylix

        # System services (Phase 3)
        self.nixosModules.pipewire
        self.nixosModules.bluetooth
        self.nixosModules.externalIo
        self.nixosModules.printer
        self.nixosModules.android
        self.nixosModules.nvidiaGraphics
        self.nixosModules.gaming
        self.nixosModules.virtualization
        self.nixosModules.docker
        self.nixosModules.syncthing
        self.nixosModules.bootWindows
        self.nixosModules.bluetoothFix
        self.nixosModules.garbageCollection

        # Server/connectivity (Phase 4)
        self.nixosModules.sshServer
        self.nixosModules.tailscale
        self.nixosModules.monitoringExporter
        # Niri sessions streamed with Sunshine/Moonlight; Umbriel uses wayvnc.
        # self.nixosModules.moonlight
        # self.nixosModules.sunshine
        self.nixosModules.wayvnc
        self.nixosModules.headless

        # Desktop foundation (Phase 5)
        self.nixosModules.desktopCommon
        self.nixosModules.sddm

        # Desktop sessions (Phase 6)
        # self.nixosModules.hyprland
        # self.nixosModules.sway
        # self.nixosModules.niri
        self.nixosModules.umbriel

        # Desktop components (Phase 7)
        self.nixosModules.noctalia
        # self.nixosModules.waybar
        self.nixosModules.hyprlock
        # self.nixosModules.mako
        self.nixosModules.rofi
        self.nixosModules.clipman
        self.nixosModules.grimScreenshot
        self.nixosModules.waylandApplets
        self.nixosModules.gammastep

        # Applications (Phase 8)
        self.nixosModules.kitty
        self.nixosModules.freecad
        self.nixosModules.nvim
        self.nixosModules.zsh
        self.nixosModules.tmux
        self.nixosModules.yazi
        self.nixosModules.vivaldi
        self.nixosModules.zenBrowser
        self.nixosModules.brave
        self.nixosModules.firefox
        self.nixosModules.googleChrome
        self.nixosModules.microsoftEdge
        self.nixosModules.obsidian
        # t3code omitted: the workstation is the T3 Connect host and runs the
        # official runtime as a user service. See
        # modules/features/applications/t3code.nix for setup.
        self.nixosModules.agentInstructions
        self.nixosModules.opencloudDesktop
        self.nixosModules.spotify
        self.nixosModules.gimp
        self.nixosModules.gthumb
        self.nixosModules.mpv
        self.nixosModules.zathura
        # self.nixosModules.libreoffice
        self.nixosModules.onlyoffice
        # self.nixosModules.nautilus # replaced by luciole
        self.nixosModules.luciole
        self.nixosModules.missionCenter
        self.nixosModules.gnomeCalculator
        self.nixosModules.vial
        self.nixosModules.kdeconnect
        self.nixosModules.codecrafters-cli

        # Settings & Environment (Phase 9)
        self.nixosModules.git
        self.nixosModules.sshConfig
        self.nixosModules.secrets
        self.nixosModules.nerdFonts
        self.nixosModules.udiskie
        self.nixosModules.devTools
        self.nixosModules.sessionVariables
        self.nixosModules.direnv
        self.nixosModules.devShellBootstrap
        self.nixosModules.userlandPackages
        self.nixosModules.bottles
        self.nixosModules.utils

        # Scripts & Utilities (Phase 10)
        self.nixosModules.powerMonitor
        self.nixosModules.yaziFloat
        self.nixosModules.brightnessExternal

        # User
        self.nixosModules.userHenhal
      ];

      # Host identity
      networking.hostName = "workstation";
      system.stateVersion = "25.05";

      # v4 is the stable fallback; change to "v5" to test the new shell.
      my.noctalia.version = "v5";

      my.syncthing = {
        user = "henhal";
        deviceName = "workstation";
        identitySopsFile = ../../secrets/syncthing/workstation.yaml;
      };

      my.userlandPackages = {
        enable = true;
        enableGui = true;
        persistentServices = [ "hermes" ];
      };

      my.monitoring.exporter = {
        enable = true;
        hubHost = "hp-server-1.tail37a5eb.ts.net";
        enableSyncthingMetrics = true;
        extraUnits = [
          "syncthing.service"
        ];
      };

      # VNC on the home LAN (wired and Wi-Fi) and Tailscale.
      my.wayvnc.interfaces = [
        "enp6s0"
        "wlp5s0"
        "tailscale0"
      ];

      # Hyprland host-specific config (re-enable with the hyprland import)
      /*
      my.hyprland = {
        monitors = [
          "HDMI-A-1,1920x1080@144,0x0,1,transform,1"
          "DP-1,2560x1440@144,1080x0,1"
        ];
        workspaceRules = [
          "1, monitor:HDMI-A-1"
          "3, monitor:HDMI-A-1"
          "2, monitor:DP-1"
          "4, monitor:DP-1"
          "5, monitor:DP-1"
          "6, monitor:DP-1"
        ];
        lockCommand = "hyprlock";
        launcher = "rofi";
        bar = "waybar";
      };
      */

      # Rofi lock command
      my.rofi.lockCommand = if config.my.noctalia.version == "v5" then "noctalia" else "hyprlock";

      # Workstation-specific NVIDIA overrides (desktop GPU doesn't need power saving)
      hardware.nvidia.powerManagement.enable = lib.mkForce false;
      boot.kernelParams = [
        "modprobe.blacklist=amdgpu"
        "mem_sleep_default=s2idle"
      ];

      # Default session
      services.displayManager.defaultSession = "umbriel";

      # Runs without monitor or keyboard: autologin, lock, Wake-on-LAN,
      # watchdog. See modules/features/system/headless.nix.
      my.headless.user = "henhal";

      # Workstation-specific hardware
      hardware.logitech.wireless.enable = true;
      hardware.logitech.wireless.enableGraphical = true;
      hardware.enableAllFirmware = true;
      hardware.firmware = [ pkgs.linux-firmware ];
      hardware.enableRedistributableFirmware = true;

      # Increase file watch limit
      boot.kernel.sysctl."fs.inotify.max_user_watches" = 524288;

      # Gnome keyring (for secrets management)
      security.pam.services.login.enableGnomeKeyring = true;
      services.gnome.gnome-keyring.enable = true;
      environment.sessionVariables.GSM_SKIP_SSH_AGENT_WORKAROUND = "1";

      # Home-manager settings
      home-manager = {
        useGlobalPkgs = false;
        useUserPackages = true;
        # Obsidian keeps its own `.backup` files inside the vault, so use a
        # distinct Home Manager backup suffix to avoid collisions during activation.
        backupFileExtension = "hm-backup";
        extraSpecialArgs = {
          inherit inputs self;
          pkgs-unstable = import inputs.nixpkgs-unstable {
            system = "x86_64-linux";
            config.allowUnfree = true;
          };
          pkgs24-11 = import inputs.nixpkgs-24-11 {
            system = "x86_64-linux";
            config.allowUnfree = true;
          };
        };

        # Per-host desktop preference overrides
        users.henhal.my.desktop = {
          terminal = "kitty";
          browser = "zen-beta";
        };
      };
    };
}
