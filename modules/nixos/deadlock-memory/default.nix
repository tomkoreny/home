# Keeps Deadlock in RAM while it runs. Type checks and image builds on this
# desktop can fill all 31 GiB, and the kernel then swapped out 5 GiB of the
# running game (28 December 2026), which stuttered as it read them back.
#
# MemoryLow makes the kernel reclaim from other cgroups first. It is best
# effort: it neither sets RAM aside nor brings back what is already swapped.
# It only counts up to what every ancestor cgroup has as well, and on those it
# would favour the whole desktop session over other users and Docker. So a path
# unit starts the service when Steam creates the game's scope, and the
# service takes the protection off again when the scope is gone.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.tomkoreny.nixos.deadlock-memory;
  common = import ../../../lib/common { };

  # More than the 8.8 GiB the game's scope held in RAM and swap together.
  amount = "10G";

  # Steam names the scope app-steam-app<app ID>-<PID>.scope.
  uid = "1000";
  scopeGlob = "/sys/fs/cgroup/user.slice/user-${uid}.slice/user@${uid}.service/app.slice/app-steam-app1422450-*.scope";

  protect = pkgs.writeShellApplication {
    name = "deadlock-memory";
    runtimeInputs = [
      config.systemd.package
      pkgs.coreutils
      pkgs.util-linux
    ];
    text = ''
      # The system manager owns the cgroups down to user@${uid}.service, the
      # user's own manager those below it.
      ancestors() {
        for unit in user.slice user-${uid}.slice user@${uid}.service; do
          systemctl set-property --runtime "$unit" MemoryLow="$1"
        done
        user_unit app.slice "$1"
      }
      user_unit() {
        setpriv --reuid=${common.user.name} --regid=users --init-groups \
          env XDG_RUNTIME_DIR=/run/user/${uid} \
          systemctl --user set-property --runtime "$1" MemoryLow="$2"
      }

      if [[ $1 == release ]]; then
        ancestors 0
        exit
      fi

      shopt -s nullglob
      scopes=(${scopeGlob})
      if ((''${#scopes[@]} == 0)); then
        exit 0
      fi
      scope=''${scopes[0]}

      ancestors ${amount}
      user_unit "''${scope##*/}" ${amount}
      echo "Protecting up to ${amount} of ''${scope##*/}"
      while [[ -d $scope ]]; do
        sleep 5
      done
    '';
  };
in
{
  options.tomkoreny.nixos.deadlock-memory.enable =
    lib.mkEnableOption "swapping out other programs before Deadlock while it runs";

  config = lib.mkIf cfg.enable {
    systemd.paths.deadlock-memory = {
      description = "Watch for Deadlock starting";
      wantedBy = [ "paths.target" ];
      pathConfig.PathExistsGlob = scopeGlob;
    };

    systemd.services.deadlock-memory = {
      description = "Keep Deadlock in RAM while it runs";
      serviceConfig = {
        Type = "exec";
        ExecStart = "${lib.getExe protect} hold";
        # Also runs when the service is stopped or fails halfway.
        ExecStopPost = "${lib.getExe protect} release";
        TimeoutStopSec = "10s";
      };
    };
  };
}
