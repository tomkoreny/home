# Home Manager activates every user's generation again on each boot, ordered
# before systemd-user-sessions, so greetd waits for it: 4 s on this desktop,
# nearly all of it cold reads from disk (125 MB in 11,000 reads for one user).
# On an ordinary boot that work changes nothing, because the nixos-rebuild
# switch that installed the generation has already activated it.
#
# Skip the run at boot when the generation it would activate is the one Home
# Manager records as active. A boot into a generation that is not active yet
# (nixos-rebuild boot, a rollback, an activation that failed) still activates
# it before anyone can log in.
#
# Activation also puts back repo-owned settings in files that programs rewrite,
# so the skipped run is not dropped: a timer starts it five minutes after boot,
# when it no longer competes with the session for the disk.
{
  config,
  lib,
  pkgs,
  utils,
  ...
}:
let
  cfg = config.tomkoreny.nixos.home-activation-after-boot;

  unitName = user: "home-manager-${utils.escapeSystemdPath user.home.username}";

  # Exit status 0 runs the activation; anything else skips it without marking
  # the unit failed.
  needed =
    user:
    pkgs.writeShellScript "home-activation-needed" ''
      if ! [[ ${user.xdg.stateHome}/home-manager/gcroots/current-home -ef ${user.home.activationPackage} ]]; then
        exit 0
      fi
      # The generation is already active. Run when asked to on a running
      # system, but not while logins are still waiting for this unit.
      ${lib.getExe' config.systemd.package "systemctl"} is-active --quiet systemd-user-sessions.service
    '';
in
{
  options.tomkoreny.nixos.home-activation-after-boot = {
    enable = lib.mkEnableOption "activating an already active Home Manager generation after boot instead of ahead of logins";
  };

  config = lib.mkIf cfg.enable {
    systemd.services = lib.mapAttrs' (
      _: user:
      lib.nameValuePair (unitName user) {
        serviceConfig.ExecCondition = needed user;
      }
    ) config.home-manager.users;

    systemd.timers = lib.mapAttrs' (
      _: user:
      lib.nameValuePair (unitName user) {
        description = "Home Manager activation skipped at boot for ${user.home.username}";
        wantedBy = [ "timers.target" ];
        timerConfig.OnBootSec = "5min";
      }
    ) config.home-manager.users;
  };
}
