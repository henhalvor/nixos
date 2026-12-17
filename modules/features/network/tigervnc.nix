# TigerVNC — preferred VNC client for the workstation's wayvnc server
# (see wayvnc.nix). Its decoder keeps up with the 2880x1800 stream where
# Remmina lags (see remmina.nix).
#
# `vncviewer` opens with the workstation filled in: ~/.config/tigervnc/
# default.tigervnc is seeded with the server, X509Plain security and the
# workstation's TLS certificate as the CA. Log in with the workstation
# password; F8 opens the menu (full screen, quit). The viewer rewrites that
# file on every connect (last server, options), so it is copied in only
# while it names no server. Empty its ServerName= line to get the default back.
#
# The CA is ~/.local/state/wayvnc/tls_cert.pem on the workstation, copied by
# hand to ~/.local/share/remmina/workstation-vnc-ca.pem (shared with Remmina).
#
# Colours: TigerVNC hardcodes a light GNOME palette in vncviewer/fltk/
# theme.cxx (no dark mode, no system colours), so the package is patched
# with the Stylix scheme (my.theme.scheme). It is set at build time, so it
# can't follow Noctalia's runtime palette.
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
    { config, lib, pkgs, ... }:
    let
      c = config.lib.stylix.colors;
      rgb = base: "${c."${base}-rgb-r"}, ${c."${base}-rgb-g"}, ${c."${base}-rgb-b"}";

      tigervnc = pkgs.tigervnc.overrideAttrs (old: {
        postPatch = (old.postPatch or "") + ''
          substituteInPlace vncviewer/fltk/theme.cxx \
            --replace-fail 'Fl::foreground(46, 52, 54);' \
                           'Fl::foreground(${rgb "base05"});' \
            --replace-fail 'Fl::background(246, 245, 244);' \
                           'Fl::background(${rgb "base01"}); Fl::background2(${rgb "base00"});' \
            --replace-fail 'Fl::set_color(FL_SELECTION_COLOR, 53, 132, 228);' \
                           'Fl::set_color(FL_SELECTION_COLOR, ${rgb "base0D"});' \
            --replace-fail 'return fl_color_average(FL_BLACK, c, 0.12);' \
                           'return fl_color_average(FL_WHITE, c, 0.12);' \
            --replace-fail 'fl_color_average(FL_WHITE, c, 0.75));' \
                           'fl_color_average(FL_WHITE, c, 0.08));'
        '';
      });

      defaults = pkgs.writeText "default.tigervnc" ''
        TigerVNC Configuration file Version 1.0

        ServerName=workstation:5900
        SecurityTypes=X509Plain
        X509CA=${config.xdg.dataHome}/remmina/workstation-vnc-ca.pem
      '';
      target = "${config.xdg.configHome}/tigervnc/default.tigervnc";
    in
    {
      home.packages = [ tigervnc ];

      home.activation.tigervncWorkstationDefaults = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        if ! grep -q '^ServerName=.' "${target}" 2>/dev/null; then
          run mkdir -p "$(dirname "${target}")"
          run install -m 600 ${defaults} "${target}"
        fi
      '';
    };
}
