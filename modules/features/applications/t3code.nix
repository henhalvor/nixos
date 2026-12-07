# T3 Code — GUI for coding agents
# Template A: NixOS-only (no packages; asserts userland AppImage support)
#
# Nix does NOT install T3 Code. The nixpkgs `t3code` package is built without
# T3 Connect's public configuration: the desktop app hides the T3 Connect
# sign-in and `t3 connect` fails with "this build is missing T3 Connect public
# configuration". T3 Code therefore lives in the mutable userland
# (docs/USERLAND.md), and this module only documents it and requires the
# userland AppImage support it depends on.
#
# Topology
#   workstation          host: official runtime as a systemd user service,
#                        signed in to T3 Connect
#   laptops (client)     official desktop AppImage via Gear Lever, signed in
#                        to the same T3 Connect account
#   phone                T3 Code mobile app, same account
#
# Laptops connect to the workstation through T3 Connect, not through a
# desktop-managed SSH environment. Only one server may own ~/.t3 on the host:
# an SSH environment that connects while the service is down starts its own
# `t3 serve` and holds the lock, and the service then fails with
# ServerAlreadyRunningError until that server is stopped.
#
# ── Client: desktop AppImage (laptops) ──────────────────────────────────────
#   Install (verify the sha512 against the release's latest-linux.yml):
#     V=0.1.8; d=~/Downloads/t3code-$V; mkdir -p $d && cd $d
#     gh release download v$V -R pingdotgg/t3code \
#       -p "T3-Code-$V-x86_64.AppImage" -p latest-linux.yml
#     python3 -I -c 'import hashlib,base64,sys;print(base64.b64encode(
#       hashlib.sha512(open(sys.argv[1],"rb").read()).digest()).decode())' \
#       T3-Code-$V-x86_64.AppImage        # compare with latest-linux.yml
#     userland install appimage "$d/T3-Code-$V-x86_64.AppImage" --yes
#   Installed as ~/AppImages/t3_code_beta.appimage, launcher entry
#   "T3 Code (Beta)". Then: account menu → sign in, and the workstation
#   environment appears by itself. Remove any old SSH environment in
#   Settings → Environments.
#   Update:   gearlever --list-updates; gearlever --update --all --yes
#             (or repeat the install with the new version)
#   Remove:   userland remove appimage:AppImages/t3_code_beta.appimage
#   Rollback: reinstall the previous AppImage the same way.
#
# ── Host: workstation service ──────────────────────────────────────────────
#   The official runtime lives in ~/.t3/runtime/versions/<version>/t3 (there
#   is no stable launcher on PATH, so call it by full path).
#     T3=~/.t3/runtime/versions/0.1.8/t3
#     $T3 connect --headless      # sign in via printed URL; installs the
#                                 # systemd user unit t3code.service
#     $T3 connect status          # expect "Other devices can reach this machine"
#     $T3 service status
#     $T3 update                  # self-update; Nix does not manage it
#   Lingering is already on (my.userlandPackages.persistentServices), so the
#   service starts at boot without a login session.
#   If the service logs ServerAlreadyRunningError, an SSH-launched server
#   owns ~/.t3: check ~/.t3/ssh-launch/*/pid, stop that process, then
#   `systemctl --user restart t3code`.
#
# Free T3 Connect accounts allow 3 *host* machines; clients (phones,
# browsers, laptops that only connect) do not count.
{ ... }:
{
  flake.nixosModules.t3code =
    { config, ... }:
    {
      assertions = [
        {
          assertion = config.my.userlandPackages.enable && config.my.userlandPackages.enableGui;
          message = "t3code: T3 Code is installed as a userland AppImage; enable my.userlandPackages.enableGui on this host.";
        }
      ];
    };
}
