# Tern's remote service on the Mac: it lets a paired phone and Tern on NixOS
# show and drive the sessions of Tern here (modules/home/tern, whose systemd
# unit does the same on NixOS).
#
# The agent is upstream's (app/tern/dist/so.stencil.tern.remote.plist) under
# upstream's label, which is how Tern sees that remote access is on: it reads
# this file in ~/Library/LaunchAgents and looks for `--user` among its strings.
# Home Manager's launchd.agents joins the arguments into one shell string, so
# Tern would find no service and write its own file over it. Here the plist is
# written out as it is, with the arguments apart.
#
# It runs in the desktop login (gui/501), not in upstream's background domain,
# which outlives a logout: the session daemon this service starts hands its
# login to every terminal, and outside the desktop login the login keychain
# refuses and no ssh agent is set (measured with herdr-core, see
# modules/home/herdr-app).
#
# So do not add this Mac on another computer with Add remote host… or `tern
# remote setup`: over ssh they take a service in the desktop login for an old
# install and move it to the background domain (1.0.3, daemon/remote/setup.rs
# and install.rs). Run there instead, with the endpoint id and fingerprint
# `tern remote host-key --user` prints here:
#
#   tern remote trust tom@<endpoint id> <fingerprint>
#   tern remote attach tom@<endpoint id>
#
# The other computer's key has to be in ~/.ssh/authorized_keys here. If the
# service was moved, `launchctl bootout user/501/so.stencil.tern.remote` and
# `launchctl bootstrap gui/501
# ~/Library/LaunchAgents/so.stencil.tern.remote.plist` move it back.
#
# It admits the keys in ~/.ssh/authorized_keys, the file `tern remote pair`
# adds a phone's key to. sshd on this Mac ignores that file
# (systems/aarch64-darwin/macos), so such a key opens Tern and not ssh, but
# Tern gives it a shell all the same: remove its line when a phone is lost.
# Clients come in through Stencil's relay (my.omp.sh) until a direct path to
# UDP 8376 answers. --no-portmap keeps it from asking whichever router the Mac
# is behind to forward that port.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.tomkoreny.darwin.tern-remote;
  common = import ../../../lib/common { };
  homeDir = common.user.homeDir { isDarwin = true; };
  tern = pkgs.callPackage ../../home/tern/package.nix { };
  label = "so.stencil.tern.remote";
in
{
  options.tomkoreny.darwin.tern-remote.enable =
    lib.mkEnableOption "Tern's remote service for paired phones and other computers";

  config = lib.mkIf cfg.enable {
    environment.userLaunchAgents."${label}.plist".text = lib.generators.toPlist { escape = true; } {
      Label = label;
      # /nix is a volume of its own and may be mounted after the login.
      ProgramArguments = [
        "/bin/sh"
        "-c"
        ''/bin/wait4path /nix/store && exec "$@"''
        "tern-remote"
        "${tern}/Applications/Tern.app/Contents/MacOS/tern"
        "remote"
        "serve"
        "--user"
        "--no-portmap"
      ];
      # The session daemon it starts hands this PATH to terminals.
      EnvironmentVariables.PATH = lib.concatStringsSep ":" [
        "/etc/profiles/per-user/${common.user.name}/bin"
        "/run/current-system/sw/bin"
        "/nix/var/nix/profiles/default/bin"
        "/opt/homebrew/bin"
        "/usr/local/bin"
        "/usr/bin"
        "/bin"
        "/usr/sbin"
        "/sbin"
      ];
      # Sessions download the cloud-only files they read, instead of failing.
      MaterializeDatalessFiles = true;
      RunAtLoad = true;
      KeepAlive = true;
      StandardErrorPath = "${homeDir}/Library/Logs/tern-remote.log";
    };
  };
}
