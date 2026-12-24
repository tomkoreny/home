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
# On macOS that service is a launchd agent, which has to be written outside
# Home Manager: modules/darwin/tern-remote.
#
# Tern does not update itself from the Nix store; the pin follows upstream
# through .github/scripts/bump-pins.py. On macOS it is upstream's signed bundle,
# unchanged, linked into ~/Applications/Home Manager Apps. What macOS lets the
# programs in it use (microphone, local network, folders) is granted to Tern by
# its signature, once by hand: Set up macOS permissions in Tern's palette.
#
# Tern offers to install and update ovnfs and ABKit itself (Settings › General).
# Both are packaged here instead, for Tern and OMP alike: what Tern or OMP
# downloads of ABKit does not start on NixOS.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.tomkoreny.tern;
  common = import ../../../lib/common { };
  sharedFonts = common.stylix.fonts pkgs inputs;
  mergeJson = import ../../../lib/merge-json.nix { inherit lib pkgs; };
  tern = pkgs.callPackage ./package.nix { };
  ovnfs = pkgs.callPackage ./ovnfs.nix { };
  inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
  settingsFile =
    if isDarwin then
      "${config.home.homeDirectory}/Library/Application Support/Tern/settings.json"
    else
      "${config.xdg.configHome}/tern/settings.json";

  # Written once, when Tern has no settings yet: the app owns the file and
  # keeps in it only what differs from its defaults. ownedSettings are the
  # exception.
  seedSettings = pkgs.writeText "tern-settings.json" (
    builtins.toJSON {
      tabs = "Vertical";
      crash_reports = false;
      auto_update = false;
      # An OMP left idle for a day in a hidden pane is stopped, its screen
      # kept, and resumes when the pane is used again.
      hibernate = {
        enabled = true;
        idle_minutes = 1440;
        visible_idle_minutes = 0;
      };
    }
  );

  # Merged into the settings on every activation, so a font picked in Tern lasts
  # until the next one. A running Tern takes them with Reload settings in its
  # palette. Sizes stay the app's, whose shortcuts for them save there too.
  ownedSettings = {
    font_family = sharedFonts.monospace.name;
    code_font = sharedFonts.monospace.name;
    ui_font = sharedFonts.sansSerif.name;
  };
in
{
  options.tomkoreny.tern = {
    enable = lib.mkEnableOption "the Tern terminal and its remote service for the phone";

    abkitPackage = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ./abkit.nix { };
      defaultText = lib.literalExpression "pkgs.callPackage ./abkit.nix { }";
      description = "The web engine linked at ~/.o2/lib/abkit, for Tern and OMP.";
    };
  };

  config = lib.mkIf cfg.enable {
    # OMP tells its agents to use ovnfs checkouts instead of git worktrees as
    # soon as it finds the command. After an update, a running daemon stays on
    # the old version until `ovnfs restart` (macOS) or
    # `systemctl --user restart ovnfs` (Linux).
    home.packages = [
      tern
      ovnfs
    ];

    # Where both Tern and OMP look for the engine. Forced, because OMP may have
    # left a link to its own download there.
    home.file.".o2/lib/abkit" = {
      source = "${cfg.abkitPackage}/versions/${cfg.abkitPackage.version}";
      force = true;
    };

    home.activation.ternSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      ternSettings=${lib.escapeShellArg settingsFile}
      if [[ ! -e "$ternSettings" ]]; then
        run install -D -m 644 ${seedSettings} "$ternSettings"
      fi
      run ${mergeJson} "$ternSettings" ${lib.escapeShellArg (builtins.toJSON ownedSettings)}
    '';

    home.activation.ternLaunchServices = lib.mkIf isDarwin (
      import ../../../lib/launch-services.nix {
        inherit lib;
        package = tern;
        app = "Tern.app";
      }
    );

    # On macOS the first ovnfs command starts the daemon. Under OMP on Linux it
    # often cannot: OMP follows the files a command changes with a seccomp
    # filter, under which setuid programs have no privileges, so in a script
    # `fusermount3` may not mount ~/checkouts. A daemon that is already running
    # needs no mount, and does not end with the session that started it.
    systemd.user.services.ovnfs = lib.mkIf isLinux {
      Unit = {
        Description = "ovnfs checkouts in ~/checkouts";
        # A restart takes the checkouts away from the agents working in them.
        X-SwitchMethod = "keep-old";
      };
      Service = {
        Type = "exec";
        ExecStart = "${lib.getExe ovnfs} serve --idle-exit 0";
        # Refused while a checkout is in use; the SIGTERM that follows forces it.
        ExecStop = "-${lib.getExe ovnfs} stop";
        Environment = [
          "PATH=${config.home.profileDirectory}/bin:/run/wrappers/bin:/run/current-system/sw/bin"
        ];
        Restart = "on-failure";
        RestartSec = 2;
        TimeoutStopSec = 10;
      };
      Install.WantedBy = [ "default.target" ];
    };

    # Upstream's unit (app/tern/dist/tern-remote-user.service) under the name
    # `tern remote install --user` gives it, which is how Tern sees that remote
    # access is on. It listens on UDP 8376, which the firewall keeps closed: a
    # phone comes in through Stencil's relay (my.omp.sh) until the two find a
    # direct path. --no-portmap keeps it from asking the router to forward the
    # port.
    systemd.user.services.tern-remote = lib.mkIf isLinux {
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
