# Automatic upgrades for a Mac nobody edits this flake on. Once a day a root
# daemon builds its host from the head of `main` on GitHub and activates it.
#
# Tom's Mac does this from the checkout he works in, as him, with a sudoers
# rule (modules/darwin/auto-upgrade). That rule is root without a password for
# anything running as the user. Here the user gets no such right: the daemon,
# its script and its state belong to root, and the repository is fixed in it.
#
#   sudo /run/current-system/sw/bin/darwin-system-upgrade [--build] <commit>
#
# does the same at once for a commit, or only builds it and prints the path.
# scripts/setup-terka-mac.sh activates the host for the first time with it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.tomkoreny.darwin.system-upgrade;
  common = import ../../../lib/common { };

  # The last run that had something to do.
  log = "/var/log/system-upgrade.log";
  # The commit last activated; its age is the time since.
  revisionFile = "/var/db/system-upgrade/revision";
  # Determinate's own program, installed by its package outside the store.
  determinateNixd = "/usr/local/bin/determinate-nixd";

  # Of the caches in lib/common only this one holds something for a Mac.
  cache =
    lib.findFirst (lib.hasInfix "cache.numtide.com") (throw "no numtide cache in lib/common")
      common.nix.substituters;
  cacheKey =
    lib.findFirst (lib.hasInfix "numtide.com") (throw "no numtide key in lib/common")
      common.nix.trustedPublicKeys;

  upgradeScript = pkgs.writeShellScriptBin "darwin-system-upgrade" ''
    set -euo pipefail
    export PATH=${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.findutils
      ]
    }:/nix/var/nix/profiles/default/bin:/usr/bin:/bin:/usr/sbin:/sbin
    export HOME=~root NIX_REMOTE=daemon

    only_build=
    if [ "''${1-}" = --build ]; then
      only_build=1
      shift
    fi
    if [ $# -gt 0 ]; then
      revision=$1
    else
      # Every hour, but only the first run that finds the Mac ready counts.
      # The user's launchd agents can only be loaded into a login, and a
      # failure half way through would leave the activation unfinished.
      [ -z "$(find ${revisionFile} -mmin -1200 2>/dev/null)" ] || exit 0
      [[ "$(pmset -g batt)" == *"AC Power"* ]] || exit 0
      launchctl print "gui/$(id -u ${lib.escapeShellArg config.system.primaryUser})" > /dev/null 2>&1 || exit 0
      exec > ${log} 2>&1
      echo "system-upgrade: started $(date)"
      # Right after a wake the network may not be back yet.
      if ! revision=$(/usr/bin/curl --fail --silent --show-error --retry 6 --retry-all-errors --retry-delay 10 \
        --header 'Accept: application/vnd.github.sha' \
        https://api.github.com/repos/${cfg.repository}/commits/main); then
        echo "system-upgrade: GitHub cannot be reached; next try in an hour"
        exit 0
      fi
    fi
    if ! [[ $revision =~ ^[0-9a-f]{40}$ ]]; then
      echo "error: not a commit: $revision" >&2
      exit 1
    fi

    nix=(
      nix --extra-experimental-features "nix-command flakes"
      --option extra-substituters ${lib.escapeShellArg cache}
      --option extra-trusted-public-keys ${lib.escapeShellArg cacheKey}
    )
    host="github:${cfg.repository}/$revision#darwinConfigurations.${cfg.host}"

    ${lib.optionalString (cfg.downloadOnly != null) ''
      # Too big to compile on a laptop. When the cache does not have it yet,
      # this fails and the Mac stays as it is.
      if ! "''${nix[@]}" build --no-link --max-jobs 0 "$host.config.tomkoreny.darwin.system-upgrade.downloadOnly"; then
        echo "error: ${lib.getName cfg.downloadOnly} of $revision cannot be downloaded ready-made" >&2
        exit 1
      fi
    ''}
    system=$("''${nix[@]}" build --no-link --print-out-paths "$host.system")
    if [ -n "$only_build" ]; then
      echo "$system"
      exit 0
    fi
    # Compared with what runs, not with the profile: the profile moves before
    # the activation, and one that failed has to be tried again.
    if [ "$system" != "$(readlink -f /run/current-system)" ]; then
      nix-env --profile /nix/var/nix/profiles/system --set "$system"
      "$system/activate"
    fi
    mkdir -p "$(dirname ${revisionFile})"
    echo "$revision" > ${revisionFile}

    # Nothing else moves Determinate Nix (modules/darwin/auto-upgrade).
    if [[ "$(${determinateNixd} version 2>/dev/null)" == *"new version of Determinate Nix is available"* ]]; then
      ${determinateNixd} upgrade
    fi
    echo "system-upgrade: $revision is active"
  '';
in
{
  options.tomkoreny.darwin.system-upgrade = {
    enable = lib.mkEnableOption "daily upgrades to this flake's main branch by a root daemon";

    host = lib.mkOption {
      type = lib.types.str;
      description = "This Mac's name under darwinConfigurations";
    };

    repository = lib.mkOption {
      type = lib.types.str;
      default = "tomkoreny/home";
      description = "GitHub repository with the flake";
    };

    downloadOnly = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = null;
      description = "Package that is never compiled on this Mac: without a build of it in a cache the upgrade waits";
    };

    package = lib.mkOption {
      type = lib.types.package;
      default = upgradeScript;
      defaultText = lib.literalMD "the upgrade script";
      readOnly = true;
      description = "The upgrade script, for the first activation";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ cfg.package ];

    launchd.daemons.system-upgrade = {
      # Through the system profile, not the store path: a changed plist makes
      # nix-darwin unload the job, and this job is the one running it then
      # (modules/darwin/auto-upgrade).
      command = "/nix/var/nix/profiles/system/sw/bin/darwin-system-upgrade";
      serviceConfig = {
        # launchd makes up a slot missed while asleep once the Mac wakes. Not
        # StartInterval, which macOS 27 parks (modules/darwin/auto-upgrade).
        StartCalendarInterval = [ { Minute = 40; } ];
        RunAtLoad = false;
        ProcessType = "Background";
      };
    };
  };
}
