# wayvnc — VNC remote desktop for Umbriel sessions
#
# Umbriel creates a laptop-sized virtual output named `vnc` (2880x1800 at
# scale 1.5 by default, matching the Galaxy Book6 Pro) when the session
# starts, and wayvnc serves that output, so a remote session gets its own
# monitor while the physical ones keep their layout. Workspace 10 lives on
# it (Mod+0 / Mod+Shift+0 in umbriel.nix). `wayvncctl output-cycle` switches
# the stream to a physical monitor during a session.
#
# Authentication is the user's login password through PAM. wayvnc only
# accepts it over an encrypted connection: VeNCrypt (TLS, used by Remmina)
# or RSA-AES. The TLS certificate and RSA key are generated on first start
# in ~/.local/state/wayvnc, so no key material lives in Nix.
#
# The firewall admits VNC only on the home LAN and Tailscale interfaces.
# Only for Umbriel hosts: the services are wanted by umbriel-session.target.
# Client side: see tigervnc.nix (remmina.nix is the fallback).
{ self, ... }:
{
  flake.nixosModules.wayvnc =
    { config, lib, ... }:
    let
      cfg = config.my.wayvnc;
    in
    {
      options.my.wayvnc = {
        port = lib.mkOption {
          type = lib.types.port;
          default = 5900;
          description = "TCP port wayvnc listens on";
        };
        interfaces = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ "tailscale0" ];
          description = "Network interfaces the firewall admits VNC on";
        };
        # Defaults match the Galaxy Book6 Pro panel, so the stream is pixel
        # for pixel and the UI is the same size as on the laptop itself.
        virtualOutputMode = lib.mkOption {
          type = lib.types.str;
          default = "2880x1800@60";
          description = "Mode of the `vnc` virtual output (WIDTHxHEIGHT@HZ)";
        };
        virtualOutputScale = lib.mkOption {
          type = lib.types.float;
          default = 1.5;
          description = "Scale of the `vnc` virtual output";
        };
      };

      config = {
        # PAM service wayvnc authenticates against (enable_pam).
        security.pam.services.wayvnc = { };

        networking.firewall.interfaces = lib.genAttrs cfg.interfaces (_: {
          allowedTCPPorts = [ cfg.port ];
        });

        home-manager.sharedModules = [ self.homeModules.wayvnc ];
      };
    };

  flake.homeModules.wayvnc =
    {
      config,
      lib,
      pkgs,
      osConfig,
      ...
    }:
    let
      cfg = osConfig.my.wayvnc;
      umbriel = lib.getExe osConfig.programs.umbriel.package;
      openssl = lib.getExe pkgs.openssl;
      stateDir = "${config.xdg.stateHome}/wayvnc";
      hostName = osConfig.networking.hostName;

      ensureKeys = pkgs.writeShellScript "wayvnc-ensure-keys" ''
        set -eu
        umask 077
        mkdir -p ${stateDir}
        if [ ! -s ${stateDir}/tls_key.pem ] || [ ! -s ${stateDir}/tls_cert.pem ]; then
          ${openssl} req -x509 -newkey ec -pkeyopt ec_paramgen_curve:secp384r1 -sha384 \
            -days 3650 -nodes -keyout ${stateDir}/tls_key.pem -out ${stateDir}/tls_cert.pem \
            -subj /CN=${hostName} -addext subjectAltName=DNS:${hostName}
        fi
        if [ ! -s ${stateDir}/rsa_key.pem ]; then
          ${openssl} genrsa -traditional -out ${stateDir}/rsa_key.pem 4096
        fi
      '';

      # Windows left on the virtual output move to another output when it
      # is destroyed. Umbriel remembers `vnc` as their home and would pull
      # them back next session, so they are moved explicitly first (see
      # Umbriel's streaming docs).
      destroyOutput = pkgs.writeShellScript "umbriel-vnc-output-destroy" ''
        set -u
        jq=${lib.getExe pkgs.jq}
        target=$(${umbriel} workspaces --json | $jq -r \
          '[.[] | select(.output != "vnc" and .active)] | (map(select(.focused)) + .) | first | "\(.name)/\(.output)" // empty')
        for id in $(${umbriel} windows --json | $jq -r '.[] | select(.workspace | startswith("vnc:")) | .id'); do
          [ -n "$target" ] || break
          ${umbriel} msg window-focus "$id"
          ${umbriel} msg window-move-to-workspace-silent "$target"
        done
        ${umbriel} output-destroy vnc >/dev/null 2>&1 || true
      '';
    in
    {
      home.packages = [ pkgs.wayvnc ];

      xdg.configFile."wayvnc/config".text = ''
        address=0.0.0.0
        port=${toString cfg.port}
        enable_auth=true
        enable_pam=true
        private_key_file=${stateDir}/tls_key.pem
        certificate_file=${stateDir}/tls_cert.pem
        rsa_private_key_file=${stateDir}/rsa_key.pem
        xkb_layout=no
      '';

      systemd.user.services.umbriel-vnc-output = {
        Unit = {
          Description = "Umbriel virtual output for VNC";
          PartOf = [ "umbriel-session.target" ];
          After = [ "umbriel-session.target" ];
        };
        Service = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStartPre = "-${umbriel} output-destroy vnc";
          ExecStart = "${umbriel} output-create vnc ${cfg.virtualOutputMode}";
          ExecStop = "${destroyOutput}";
        };
        Install.WantedBy = [ "umbriel-session.target" ];
      };

      systemd.user.services.wayvnc = {
        Unit = {
          Description = "wayvnc VNC server";
          PartOf = [ "umbriel-session.target" ];
          Requires = [ "umbriel-vnc-output.service" ];
          # Ordering after the target stops systemd adding the implicit
          # target-after-wayvnc order, which cycled through the output unit.
          After = [
            "umbriel-session.target"
            "umbriel-vnc-output.service"
          ];
        };
        Service = {
          ExecStartPre = "${ensureKeys}";
          ExecStart = "${lib.getExe pkgs.wayvnc} --output=vnc --max-fps=60";
          Restart = "on-failure";
          RestartSec = 3;
        };
        Install.WantedBy = [ "umbriel-session.target" ];
      };
    };
}
