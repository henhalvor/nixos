# Remmina — remote desktop client, with a VNC profile for the workstation's
# wayvnc server (see wayvnc.nix). Replaces Moonlight on Umbriel hosts.
#
# Prefer TigerVNC (tigervnc.nix). Remmina's VNC client decodes and draws
# on one thread and rescales every frame on a fractionally scaled panel,
# so it can't keep up with the 2880x1800 stream: it lags badly while
# TigerVNC stays smooth. Kept as a fallback.
#
# Remmina rewrites its profiles (window size, last view mode), so the
# profile is copied in once instead of linked from the store. Delete
# ~/.local/share/remmina/workstation-vnc.remmina to get the default back.
# Remmina asks for the password on connect (the workstation login password).
#
# quality=2 ("Good") uses Tight encoding with JPEG. "Best" (9) drops Tight
# for lossless zlib, which can't keep up with a 2880x1800 stream.
{ self, ... }:
{
  flake.nixosModules.remmina =
    { ... }:
    {
      home-manager.sharedModules = [ self.homeModules.remmina ];
    };

  flake.homeModules.remmina =
    { config, lib, pkgs, ... }:
    let
      profile = pkgs.writeText "workstation-vnc.remmina" ''
        [remmina]
        name=Workstation (Umbriel)
        group=
        protocol=VNC
        server=workstation:5900
        username=henhal
        colordepth=32
        quality=2
        showcursor=0
        viewonly=0
        disableclipboard=0
        disableencryption=0
        scale=1
        keyboard_grab=1
        window_maximize=1
      '';
      target = "${config.xdg.dataHome}/remmina/workstation-vnc.remmina";
    in
    {
      home.packages = [ pkgs.remmina ];

      home.activation.remminaWorkstationProfile = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        if [ ! -e "${target}" ]; then
          run mkdir -p "$(dirname "${target}")"
          run install -m 600 ${profile} "${target}"
        fi
      '';
    };
}
