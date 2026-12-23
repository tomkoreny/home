# Tern (github.com/stencil-hq/tern): a terminal from OMP's authors, on trial
# beside the Herdr app (modules/home/herdr-app), which keeps every existing
# session. OMP draws its own interface in it over Tern's Surface Protocol, so
# nothing like the herdr-chat fork is needed. Its session daemon keeps the
# terminals when the window closes and starts OMP again after a reboot.
#
# The remote service lets Tern on the phone show and drive the same sessions.
# A phone is paired once by hand, with the code `tern remote pair` prints (or
# Connect from mobile… in the window's palette): that adds the phone's key to
# ~/.ssh/authorized_keys, so a paired phone can do what an SSH login can.
#
# Tern does not update itself from the Nix store; the pin follows upstream
# through .github/scripts/bump-pins.py.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.tomkoreny.tern;
  tern = pkgs.callPackage ./package.nix { };

  # Written once, when Tern has no settings yet: the app owns the file and
  # keeps in it only what differs from its defaults.
  seedSettings = pkgs.writeText "tern-settings.json" (
    builtins.toJSON {
      tabs = "Vertical";
      crash_reports = false;
      auto_update = false;
    }
  );
in
{
  options.tomkoreny.tern.enable = lib.mkEnableOption "the Tern terminal and its remote service for the phone";

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = pkgs.stdenv.hostPlatform.system == "x86_64-linux";
        message = "The Tern module packages only the x86_64 Linux release.";
      }
    ];

    home.packages = [ tern ];

    home.activation.ternSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      ternSettings=${lib.escapeShellArg "${config.xdg.configHome}/tern/settings.json"}
      if [[ ! -e "$ternSettings" ]]; then
        run install -D -m 644 ${seedSettings} "$ternSettings"
      fi
    '';

    # Upstream's unit (app/tern/dist/tern-remote-user.service) under the name
    # `tern remote install --user` gives it, which is how Tern sees that remote
    # access is on. It listens on UDP 8376, which the firewall keeps closed: a
    # phone comes in through Stencil's relay (my.omp.sh) until the two find a
    # direct path. --no-portmap keeps it from asking the router to forward the
    # port.
    systemd.user.services.tern-remote = {
      Unit = {
        Description = "Tern remote sessions for paired devices";
        StartLimitIntervalSec = 60;
        StartLimitBurst = 10;
      };
      Service = {
        Type = "exec";
        ExecStart = "${lib.getExe tern} remote serve --user --no-portmap";
        # The session daemon it starts hands this PATH to terminals.
        Environment = [
          "PATH=${config.home.profileDirectory}/bin:/run/wrappers/bin:/run/current-system/sw/bin"
        ];
        Restart = "on-failure";
        RestartSec = 2;
        RestartPreventExitStatus = 2;
        # A stop ends only the service: the session daemon and every terminal
        # in it outlive a restart or an update.
        KillMode = "process";
        TimeoutStopSec = 10;
      };
      Install.WantedBy = [ "default.target" ];
    };
  };
}
