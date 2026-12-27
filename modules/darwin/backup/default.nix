# Backup of this Mac with restic to the homelab's MinIO (bucket `macos-v2` on the
# storage container), the counterpart of modules/nixos/desktop-backup. The
# homelab mirrors its buckets to Backblaze B2 every night, and that mirror is
# the off-site copy.
#
# What goes in: /Users, minus what can be downloaded or rebuilt again (the
# exclude list below). iCloud Drive is left out there and backed up separately,
# as far as `icloudPaths` names its folders.
#
# iCloud folders. macOS keeps most of their files online-only, and reading one
# downloads it. They are a snapshot of their own, so that a file iCloud does
# not deliver leaves only that snapshot incomplete. Its first run downloads
# everything; later ones read only what changed. That needs `--ignore-ctime`:
# macOS changes a file's ctime, and nothing else, when it downloads the file
# and again when it frees the space (measured 2026-12-27), and restic would
# take each for an edit and download the file again. A first run is slow,
# because restic waits for each file: `brctl download <file>`, run as the
# user, has iCloud fetch files ahead of it, 100 small ones in 7 seconds.
#
# Recover the age keyring separately: it unlocks the repository password.
# What stays out: everything outside /Users. Checked there so far is only
# Homebrew's service data in /opt/homebrew/var, where a database would live.
# Since 2026-11-15 no database server is installed there: the PostgreSQL and
# MariaDB clusters it had held no rows and went with their servers. Redis,
# which is declared, has a 1.6 kB dump from April 2026. A database there that
# comes to hold real data needs a dump written into /Users before the
# snapshot, as modules/nixos/desktop-backup does for its containers: a copy
# of a running server's files is not a consistent one.
#
# When: a laptop is not always home, and MinIO is on the home network. The
# controller (backup.sh) runs every three hours and takes a snapshot when the
# last one is older than 20 hours, the Mac is on mains power and it is at
# home: the interface that leads to MinIO has an address of the home's IPv6
# prefix, and MinIO answers. Otherwise it does nothing and records nothing.
# SketchyBar shows `backup` when a run failed and `no backup` when none has
# finished for a week.
#
# Full Disk Access. macOS keeps Mail, Messages, Photos, other apps' data and
# more from every program without it, root included, and grants it to one
# exact program: a path and a code hash. So the snapshot is taken by
# upstream's release binary, pinned here and copied to a fixed path
# (resticPath), run as a launchd job of its own so that it is the program
# macOS judges. It needs the grant once, by hand: System Settings > Privacy &
# Security > Full Disk Access > +, then that file. A new `resticVersion` needs
# it again, which is why bump-pins.py only opens an issue for it.
#
# Incomplete snapshots. restic also writes a snapshot when it could not read
# some files (exit status 3), which without the grant is every run. Every
# snapshot is therefore written with the tag `unconfirmed`, and the controller
# takes the tag off only after a run in which restic read everything. Only
# such a run is followed by `forget --prune`, and that thins the two kinds out
# apart: an unconfirmed snapshot is never the one kept for a day, week or
# month in place of a complete one, and a run that went wrong deletes nothing.
# An incomplete run shows as failed on the bar.
#
#   nix shell nixpkgs#restic nixpkgs#jq -c python3 -B modules/darwin/backup/test_backup.py
#
# runs those decisions against a scratch repository.
#
# Restoring, as root:
#   mac-backup-restic snapshots
#   mac-backup-restic restore latest --target /tmp/restore --include /Users/tom/some/path
#
# The repository password and the MinIO credentials are in
# secrets/restic/macos.yaml, encrypted to this Mac's key and to the NixOS
# desktop's, so losing the Mac does not lose the way into its backup.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.tomkoreny.darwin.backup;
  common = import ../../../lib/common { };
  inherit (common.darwinBackup) log statusFile;

  secretsFile = ../../../secrets/restic/macos.yaml;
  # The storage container's address in the home's IPv6 prefix, not the IPv4
  # one (10.10.50.33) that the desktop uses: the home Wi-Fi hands out IPv6
  # only, and IPv4 from it does not reach the storage VLAN. The lower half
  # comes from the container's MAC address, so the address holds for as long
  # as the provider's prefix does.
  minioHost = "2a0d:3344:78f0:9f06:7c5c:7eff:fe2d:db2b";
  minioPort = "9000";
  # The Wi-Fi, desktop and storage VLANs are 2a0d:3344:78f0:9f01, :9f07 and
  # :9f06; what they share stands for the home network.
  homePrefix = "2a0d:3344:78f0:9f";
  # Plain HTTP inside the home network; restic encrypts everything before it
  # leaves this machine.
  minio = "http://[${minioHost}]:${minioPort}";
  bucket = "macos-v2";
  repository = "s3:${minio}/${bucket}";
  password = config.sops.secrets."mac-backup/password".path;
  s3Credentials = config.sops.secrets."mac-backup/s3-credentials".path;
  cacheDir = "/Library/Caches/mac-backup";

  resticVersion = "0.19.1";
  resticRelease = pkgs.fetchurl {
    url = "https://github.com/restic/restic/releases/download/v${resticVersion}/restic_${resticVersion}_darwin_arm64.bz2";
    hash = "sha256-e+ChRMzDd4gPKUIEqicdduS3lVS0KnURUdQlzm66wUM=";
  };
  # Unpacked and nothing else: the bytes, and with them the code hash macOS
  # ties the grant to, only change with resticVersion.
  resticBinary = pkgs.runCommand "restic-${resticVersion}-darwin-arm64" { } ''
    ${pkgs.bzip2}/bin/bunzip2 -c ${resticRelease} > $out
    chmod 755 $out
  '';
  # A store path would move with every nixpkgs bump and take the grant along.
  resticPath = "/usr/local/libexec/mac-backup/restic";
  snapshotLabel = "${config.launchd.labelPrefix}.mac-backup-snapshot";
  unconfirmedTag = "unconfirmed";

  icloudLabel = "${snapshotLabel}-icloud";
  icloudStatusFile = "/var/db/mac-backup/status-icloud.json";

  marker = import ../../../lib/backup-marker.nix {
    inherit pkgs lib bucket;
    endpoint = minio;
  };

  # Dependencies and build output, wherever a project is.
  rebuildable = [
    "node_modules"
    ".pnpm-store"
    ".next"
  ];

  # Only what can be downloaded or rebuilt again. Each entry names the
  # regenerable directory itself, never a parent that also holds something a
  # person made.
  excludeFile = pkgs.writeText "mac-backup-exclude" (
    lib.concatLines (
      [
        "/Users/*/.config/sops/age"
        # iCloud Drive, which `icloudPaths` covers, and other cloud folders.
        # Desktop and Documents are in iCloud Drive on this Mac.
        "/Users/*/Library/Mobile Documents"
        "/Users/*/Library/CloudStorage"
        "/Users/*/Desktop"
        "/Users/*/Documents"
        "/Users/*/Library/Caches"
        "/Users/*/Library/Logs"
        # What Xcode builds or downloads again: build products, simulators,
        # device symbols, documentation. Its user data (key bindings,
        # provisioning profiles) and archives are in the same folder and stay.
        "/Users/*/Library/Developer/Xcode/DerivedData"
        "/Users/*/Library/Developer/Xcode/DocumentationCache"
        "/Users/*/Library/Developer/Xcode/* DeviceSupport"
        "/Users/*/Library/Developer/CoreSimulator"
        "/Users/*/Library/Developer/XCTestDevices"
        "/Users/*/Library/Containers/*/Data/Library/Caches"
        "/Users/*/.cache"
        "/Users/*/.Trash"
        "/Users/*/.npm"
        "/Users/*/.bun/install/cache"
        "/Users/*/.cargo/registry"
        "/Users/*/.cargo/git"
        "/Users/*/.rustup"
        "/Users/*/.gradle"
        "/Users/*/.pub-cache"
        "/Users/*/go/pkg"
        "/Users/*/Library/pnpm"
        "/Users/*/.local/share/pnpm"
        "/Users/*/.local/share/uv"
        "/Users/*/.ollama/models"
        "/Users/*/.local/share/strata/Strata-data/models"
        # OrbStack's virtual disk and its mount of the machines inside it.
        "/Users/*/Library/Group Containers/HUAQ24HBR6.dev.orbstack"
        "/Users/*/OrbStack"
        # Installed programs and SDKs.
        "/Users/*/Applications"
        "/Users/*/flutter-sdk"
        "/Users/*/Library/Android"
        "/Users/*/Library/Application Support/Autodesk/webdeploy"
        "/Users/*/Library/Application Support/Steam/steamapps/common"
        "/Users/*/Library/Application Support/Steam/steamapps/shadercache"
        "/Users/*/Library/Application Support/Steam/steamapps/downloading"
        # Installers.
        "/Users/*/Downloads/*.dmg"
        "/Users/*/Downloads/*.pkg"
        "/Users/*/Downloads/*.iso"
        # Browser and Electron caches inside otherwise wanted profiles.
        "/Users/*/Library/Application Support/**/Cache"
        "/Users/*/Library/Application Support/**/Code Cache"
        "/Users/*/Library/Application Support/**/GPUCache"
        "/Users/*/Library/Application Support/**/Service Worker/CacheStorage"
      ]
      ++ rebuildable
      ++ cfg.exclude
    )
  );

  icloudExcludeFile = pkgs.writeText "mac-backup-icloud-exclude" (
    lib.concatLines (rebuildable ++ cfg.exclude)
  );

  # A snapshot job. The controller below starts it, never launchd on its own.
  snapshotJob = arguments: {
    ProgramArguments = [
      resticPath
      "backup"
      "--repo"
      repository
      "--password-file"
      password
      "--cache-dir"
      cacheDir
      "--host"
      config.networking.hostName
      "--one-file-system"
      "--tag"
      unconfirmedTag
      "--exclude-caches"
    ]
    ++ arguments;
    EnvironmentVariables.AWS_SHARED_CREDENTIALS_FILE = s3Credentials;
    RunAtLoad = false;
    ProcessType = "Background";
    LowPriorityIO = true;
    StandardOutPath = log;
    StandardErrorPath = log;
  };

  # restic for everything but the snapshot: none of it reads the Mac's files,
  # so the nixpkgs build does.
  restic = pkgs.writeShellScriptBin "mac-backup-restic" ''
    export AWS_SHARED_CREDENTIALS_FILE=${s3Credentials}
    exec ${lib.getExe pkgs.restic} --repo ${repository} --password-file ${password} --cache-dir ${cacheDir} "$@"
  '';

  controller = pkgs.writeShellScript "mac-backup" ''
    set -u
    PATH=/usr/bin:/bin:/usr/sbin:/sbin
    RESTIC=${lib.getExe restic}
    JQ=${lib.getExe pkgs.jq}
    HOST=${config.networking.hostName}
    NAME=${config.networking.hostName}
    MARK=${marker}
    export AWS_SHARED_CREDENTIALS_FILE=${s3Credentials}
    STATUS=${statusFile}
    LOG=${log}
    SNAPSHOT_JOB=${snapshotLabel}
    SNAPSHOT_PROGRAM=${resticPath}
    UNCONFIRMED=${unconfirmedTag}
    MINIO_HOST=${minioHost}
    MINIO_PORT=${minioPort}
    HOME_PREFIX=${homePrefix}
    ICLOUD_SNAPSHOT_JOB=${lib.optionalString (cfg.icloudPaths != [ ]) icloudLabel}
    ICLOUD_STATUS=${icloudStatusFile}
    . ${./backup.sh}
    main
  '';
in
{
  options.tomkoreny.darwin.backup = {
    enable = lib.mkEnableOption "the restic backup of this Mac to the homelab";

    exclude = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "/Users/tom/scratch" ];
      description = ''
        Further paths on this host that are not worth a backup, in restic's
        exclude syntax.
      '';
    };

    icloudPaths = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "/Users/tom/Documents" ];
      description = ''
        Folders in iCloud Drive to back up as a snapshot of their own. The
        first run downloads every file in them that is only online.
      '';
    };
  };

  # The launchd key is newer than nix-darwin's list of them.
  options.launchd.daemons = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        options.serviceConfig = lib.mkOption {
          type = lib.types.submodule {
            options.MaterializeDatalessFiles = lib.mkOption {
              type = lib.types.nullOr lib.types.bool;
              default = null;
              description = "Whether reading an online-only file downloads it (launchd.plist(5)).";
            };
          };
        };
      }
    );
  };

  config = lib.mkIf cfg.enable {
    sops.secrets."mac-backup/password" = {
      sopsFile = secretsFile;
      key = "password";
    };
    sops.secrets."mac-backup/s3-credentials" = {
      sopsFile = secretsFile;
      key = "s3_credentials";
    };

    environment.systemPackages = [ restic ];

    # Executable by root alone, so that a program with Full Disk Access is not
    # there for everything else on the Mac to run; readable by all, because
    # System Settings has to read the file to add it.
    system.activationScripts.postActivation.text = lib.mkAfter ''
      if ! /usr/bin/cmp -s ${resticBinary} ${resticPath}; then
        echo "installing restic ${resticVersion} at ${resticPath}; it needs Full Disk Access granted again" >&2
        /bin/mkdir -p "$(/usr/bin/dirname ${resticPath})"
        /usr/bin/install -m 0744 -o root -g wheel ${resticBinary} ${resticPath}
      fi
    '';

    launchd.daemons.mac-backup-snapshot.serviceConfig = snapshotJob [
      "--exclude-file"
      "${excludeFile}"
      "/Users"
    ];
    launchd.daemons.mac-backup-snapshot-icloud = lib.mkIf (cfg.icloudPaths != [ ]) {
      serviceConfig =
        snapshotJob (
          [
            "--ignore-ctime"
            "--exclude-file"
            "${icloudExcludeFile}"
          ]
          ++ cfg.icloudPaths
        )
        // {
          MaterializeDatalessFiles = true;
        };
    };

    launchd.daemons.mac-backup = {
      command = "${controller}";
      serviceConfig = {
        # Calendar slots, because macOS 27 parks StartInterval jobs (see
        # modules/darwin/auto-upgrade). A slot missed asleep runs at wake.
        StartCalendarInterval =
          map
            (hour: {
              Hour = hour;
              Minute = 20;
            })
            [
              0
              3
              6
              9
              12
              15
              18
              21
            ];
        RunAtLoad = false;
        StandardOutPath = log;
        StandardErrorPath = log;
      };
    };

    # Both jobs start anew for every run, so newsyslog can rotate between runs.
    system.newsyslog = {
      enable = true;
      files.mac-backup = [
        {
          logfilename = log;
          mode = "644";
          count = 3;
          # In kilobytes.
          size = "10240";
          flags = [ "Z" ];
        }
      ];
    };
  };
}
