# Lenovo Yoga Pro 7 — system configuration
# Source: systems/lenovo-yoga-pro-7/configuration.nix + hosts/lenovo-yoga-pro-7.nix
{
  self,
  inputs,
  ...
}:
{
  flake.nixosModules.lenovoYogaPro7Config =
    {
      pkgs,
      config,
      lib,
      ...
    }:
    {
      imports = [
        # Hardware
        self.nixosModules.lenovoYogaPro7Hardware

        # Core
        self.nixosModules.base
        self.nixosModules.bootloader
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
        self.nixosModules.systemdLogind
        self.nixosModules.virtualization
        self.nixosModules.syncthing
        self.nixosModules.amdGraphics
        self.nixosModules.minimalBattery
        self.nixosModules.garbageCollection

        # Server/connectivity (Phase 4)
        self.nixosModules.sshServer
        self.nixosModules.tailscale
        self.nixosModules.monitoringExporter
        # self.nixosModules.moonlight # Sunshine is off on the workstation
        self.nixosModules.remmina
        self.nixosModules.tigervnc

        # Desktop foundation (Phase 5)
        self.nixosModules.desktopCommon
        self.nixosModules.sddm

        # Desktop sessions (Phase 6)
        # self.nixosModules.hyprland
        # self.nixosModules.niri
        self.nixosModules.umbriel
        # self.nixosModules.sway
        # self.nixosModules.gnome

        # Desktop components (Phase 7)
        # self.nixosModules.mako
        self.nixosModules.noctalia
        self.nixosModules.swaylock
        self.nixosModules.swayidle
        self.nixosModules.rofi
        self.nixosModules.clipman
        self.nixosModules.grimScreenshot
        self.nixosModules.waylandApplets
        self.nixosModules.gammastep

        # Applications (Phase 8)
        self.nixosModules.kitty
        self.nixosModules.freecad
        self.nixosModules.thunderbird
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
        self.nixosModules.t3code
        self.nixosModules.agentInstructions
        self.nixosModules.opencloudDesktop
        self.nixosModules.spotify
        self.nixosModules.gimp
        self.nixosModules.gthumb
        self.nixosModules.mpv
        self.nixosModules.zathura
        self.nixosModules.onlyoffice
        # self.nixosModules.nautilus # replaced by luciole
        self.nixosModules.luciole
        self.nixosModules.missionCenter
        self.nixosModules.gnomeCalculator
        self.nixosModules.vial
        self.nixosModules.kdeconnect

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

        # User
        self.nixosModules.userHenhal
      ];

      # Host identity
      networking.hostName = "lenovo-yoga-pro-7";
      system.stateVersion = "25.05";

      # v4 is the stable fallback; change to "v5" to test the new shell.
      my.noctalia.version = "v5";

      my.swayidle = {
        lockCommand = if config.my.noctalia.version == "v5" then "noctalia" else "swaylock";
        session = "umbriel";
        # Noctalia runs the timeouts so video playback (D-Bus inhibit) keeps
        # the screen awake.
        idleBackend = if config.my.noctalia.version == "v5" then "noctalia" else "swayidle";
      };

      # Same scale as the Galaxy Book6 Pro.
      my.umbriel.laptopPanelScale = 1.5;

      my.rofi.lockCommand = if config.my.noctalia.version == "v5" then "noctalia" else "swaylock";

      my.syncthing = {
        user = "henhal";
        deviceName = "yoga-pro-7";
        identitySopsFile = ../../secrets/syncthing/lenovo-yoga-pro-7.yaml;
      };

      my.userlandPackages = {
        enable = true;
        enableGui = true;
      };

      my.monitoring.exporter = {
        enable = true;
        hubHost = "hp-server-1.tail37a5eb.ts.net";
        enableBattery = true;
        enableSyncthingMetrics = true;
        extraUnits = [
          "syncthing.service"
        ];
      };

      # Default session
      services.displayManager.defaultSession = "umbriel";

      # # Hyprland host-specific config
      # my.hyprland = {
      #   monitors = [
      #     "eDP-1,2560x1600@60,0x0,1.6"
      #   ];
      #   workspaceRules = [
      #     "2, monitor:DP-9"
      #     "3, monitor:DP-9"
      #     "1, monitor:DP-8"
      #     "1, monitor:eDP-1"
      #     "2, monitor:eDP-1"
      #     "3, monitor:eDP-1"
      #   ];
      #   lockCommand = "hyprlock";
      #   launcher = "rofi";
      # };
      #
      # Laptop-specific hardware
      hardware.graphics = {
        enable = true;
        enable32Bit = true;
      };

      # Keep short lid closures as fast modern standby, then hibernate after
      # two hours to avoid continued battery drain during longer closures.
      # The swapfile resume configuration lives in hardware.nix.
      services.logind.settings.Login.HandleLidSwitch = lib.mkForce "suspend-then-hibernate";
      systemd.sleep.extraConfig = ''
        HibernateDelaySec=2h
      '';

      # Logitech wireless peripherals
      hardware.logitech.wireless.enable = true;
      hardware.logitech.wireless.enableGraphical = true;

      # Fixes battery percentage in hyprpanel
      services.upower.enable = true;

      # Drivers for usb-c to ethernet adapter
      boot.kernelModules = [ "ax88179_178a" ];

      # Home-manager settings
      home-manager = {
        useGlobalPkgs = false;
        useUserPackages = true;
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
