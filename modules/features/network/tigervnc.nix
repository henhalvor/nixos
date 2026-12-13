# TigerVNC — preferred VNC client for the workstation's wayvnc server
# (see wayvnc.nix). Its decoder keeps up with the 2880x1800 stream where
# Remmina lags (see remmina.nix).
#
# Connect with the workstation's TLS certificate as the CA and log in with
# the workstation password; F8 opens the menu (full screen, quit):
#   vncviewer -SecurityTypes X509Plain \
#     -X509CA ~/.local/share/remmina/workstation-vnc-ca.pem workstation:5900
# The certificate is ~/.local/state/wayvnc/tls_cert.pem on the workstation.
#
# It runs through Xwayland; umbriel.nix sets xwayland_native_resolution on
# laptops so the stream is shown pixel for pixel on the scaled panel.
{ self, ... }:
{
  flake.nixosModules.tigervnc =
    { ... }:
    {
      home-manager.sharedModules = [ self.homeModules.tigervnc ];
    };

  flake.homeModules.tigervnc =
    { pkgs, ... }:
    {
      home.packages = [ pkgs.tigervnc ];
    };
}
