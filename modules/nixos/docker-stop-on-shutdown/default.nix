# Docker runs with live-restore here (the NixOS default), so a daemon restart
# during an upgrade leaves the containers running. The same setting makes
# dockerd exit at shutdown without stopping them: their containerd-shim
# processes outlive docker.service, and systemd-shutdown then waits out its
# 90-second timeout on them before every reboot and power-off.
#
# Stop the containers through Docker while the daemon is still up, at shutdown
# only. `docker stop` counts as stopping by hand, after which an
# `unless-stopped` container stays down across the reboot, so the ones the
# daemon would have brought back are recorded and started again on boot.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.tomkoreny.nixos.docker-stop-on-shutdown;

  script = pkgs.writeShellApplication {
    name = "docker-stop-on-shutdown";
    runtimeInputs = [
      config.virtualisation.docker.package
      config.systemd.package
      pkgs.coreutils
      pkgs.gawk
    ];
    text = ''
      state="$STATE_DIRECTORY/restart"

      case "$1" in
        start)
          [[ -s $state ]] || exit 0
          mapfile -t ids < <(sort -u "$state")
          docker start "''${ids[@]}" >/dev/null ||
            echo "not every container stopped at shutdown could be started again" >&2
          rm -f "$state"
          ;;
        stop)
          # Every stop of this unit lands here; only a shutdown may stop
          # containers.
          shutdown_jobs=$(systemctl list-jobs --no-legend --plain shutdown.target)
          [[ $shutdown_jobs == *" start "* ]] || exit 0
          # `docker ps` would start a stopped daemon through its socket.
          systemctl is-active --quiet docker.service || exit 0

          mapfile -t running < <(docker ps --quiet)
          [[ ''${#running[@]} -gt 0 ]] || exit 0
          # One "<restart policy> <id>" line per container. A container that
          # could not be inspected is left alone rather than stopped without a
          # record of whether to start it again.
          inspected=$(docker inspect --format '{{.HostConfig.RestartPolicy.Name}} {{.Id}}' "''${running[@]}" || true)
          awk '$1 == "always" || $1 == "unless-stopped" { print $2 }' <<<"$inspected" >>"$state"
          mapfile -t ids < <(awk 'NF { print $NF }' <<<"$inspected")
          [[ ''${#ids[@]} -gt 0 ]] || exit 0
          docker stop "''${ids[@]}" >/dev/null || true
          ;;
      esac
    '';
  };
in
{
  options.tomkoreny.nixos.docker-stop-on-shutdown = {
    enable = lib.mkEnableOption "stopping Docker containers at shutdown and starting them again on boot";
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.virtualisation.docker.enable;
        message = "tomkoreny.nixos.docker-stop-on-shutdown needs virtualisation.docker.enable.";
      }
    ];

    systemd.services.docker-stop-on-shutdown = {
      description = "Stop Docker containers at shutdown and start them again on boot";
      wantedBy = [ "multi-user.target" ];
      # Ordered after the daemon, so ExecStop runs while it is still up. Not
      # `requires`: a daemon restart must not stop this unit.
      after = [ "docker.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        StateDirectory = "docker-stop-on-shutdown";
        ExecStart = "${lib.getExe script} start";
        ExecStop = "${lib.getExe script} stop";
        # Docker gives a container ten seconds before it kills it.
        TimeoutStopSec = "45s";
      };
    };
  };
}
