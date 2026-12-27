# Nightly restic backup of this desktop to the homelab's MinIO (bucket `desktop-v2`
# on the storage container). The homelab mirrors its buckets to Backblaze B2
# every night (homelab-services: clusters/proxmox-lab/proxmox/offsite-sync),
# and that mirror is the off-site copy. The bucket is versioned and the mirror
# reads it as it was when the mirror started, so a backup or prune running at
# the same time cannot leave a half-updated repository in B2.
#
# What goes in: every home directory, the Secure Boot keys, every named Docker
# volume, and dumps of the databases in running containers (dump-databases.sh).
#
# Restoring, as root:
#   restic-desktop snapshots
#   restic-desktop restore latest --target /tmp/restore --include /home/tom/some/path
#
# The repository password and the MinIO credentials are in
# secrets/restic/desktop.yaml. The password is the only way into the
# repository, so it also has to exist somewhere that is not this machine.
# Recover the user and system age identities separately before activation.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.tomkoreny.nixos.desktop-backup;

  secretsFile = ../../../secrets/restic/desktop.yaml;
  stateDir = "/var/lib/desktop-backup";
  dumpDir = "${stateDir}/dumps";
  # In the unit's RuntimeDirectory, so it is gone once the run is over.
  dumpFailures = "/run/restic-backups-desktop/dump-failures";
  checkoutMounts = "/run/restic-backups-desktop/checkout-mounts";

  minio = "http://10.10.50.33:9000";
  bucket = "desktop-v2";
  marker = import ../../../lib/backup-marker.nix {
    inherit pkgs lib bucket;
    endpoint = minio;
  };

  dumpDatabases = pkgs.writeShellApplication {
    name = "desktop-backup-dump-databases";
    runtimeInputs = [
      config.virtualisation.docker.package
      pkgs.coreutils
      pkgs.gnugrep
    ];
    text = builtins.readFile ./dump-databases.sh;
  };

  # Anonymous volumes are named by a 64-digit hash. Nothing refers to them by
  # name, so they are scratch space by construction.
  anonymousVolume = lib.concatStrings (lib.genList (_: "[0-9a-f]") 64);
in
{
  options.tomkoreny.nixos.desktop-backup = {
    enable = lib.mkEnableOption "the nightly restic backup of this desktop to the homelab";

    disposableVolumes = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "myproject_vendor" ];
      description = ''
        Named Docker volumes that are deliberately not backed up, in the
        system's Docker root and in a user's rootless one. Every other named
        volume is included, so a new compose project is covered without being
        listed anywhere.
      '';
    };

    exclude = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "/home/tom/scratch" ];
      description = ''
        Further paths on this host that are not worth a backup, in restic's
        exclude syntax.
      '';
    };

    keep = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "/home/tom/.cache/some-project" ];
      description = ''
        Entries directly inside an excluded cache directory that are backed up
        after all, for data that lives where caches normally do.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    sops.secrets."desktop-backup/password" = {
      sopsFile = secretsFile;
      key = "password";
    };
    sops.secrets."desktop-backup/s3-env" = {
      sopsFile = secretsFile;
      key = "s3_env";
    };

    services.restic.backups.desktop = {
      # Plain HTTP on the private storage VLAN; restic encrypts everything
      # before it leaves this machine.
      repository = "s3:${minio}/${bucket}";
      passwordFile = config.sops.secrets."desktop-backup/password".path;
      environmentFile = config.sops.secrets."desktop-backup/s3-env".path;

      paths = [
        "/home"
        "/etc/secureboot"
        "/etc/ssh"
        "/var/lib/bluetooth" # pairings
        "/var/lib/nixos" # uid and gid assignments
        "/var/lib/docker/volumes"
        dumpDir
      ];

      exclude = [
        # Keep the identities that unlock the repository password out of restic.
        "/home/*/.config/sops/age"
        # Exclude only regenerable subdirectories, not saves or volume data.
        # Child by child, so that `keep` can bring one of them back.
        "/home/*/.cache/*"
        "/home/*/.npm"
        "/home/*/.bun/install/cache"
        "/home/*/.cargo/registry"
        "/home/*/.cargo/git"
        "/home/*/.rustup"
        "/home/*/.local/share/Trash"
        "/home/*/.local/share/pnpm/store"
        # IDE installations; settings live in ~/.config/JetBrains.
        "/home/*/.local/share/JetBrains/Toolbox/apps"
        # Steam: installed games, shader caches, workshop downloads and the
        # client's own runtimes. Saves and settings (userdata, config and the
        # Proton prefixes in steamapps/compatdata) stay in.
        "/home/*/.local/share/Steam/steamapps/common"
        "/home/*/.local/share/Steam/steamapps/shadercache"
        "/home/*/.local/share/Steam/steamapps/workshop"
        "/home/*/.local/share/Steam/steamapps/downloading"
        "/home/*/.local/share/Steam/steamapps/temp"
        "/home/*/.local/share/Steam/ubuntu12_32"
        "/home/*/.local/share/Steam/ubuntu12_64"
        "/home/*/.local/share/Steam/steamrt32"
        "/home/*/.local/share/Steam/steamrt64"
        "/home/*/.local/share/Steam/package"
        "/home/*/.local/share/Steam/appcache"
        "/home/*/.local/share/Steam/config/htmlcache"
        # Rootless Docker: image layers and build cache. Its volumes stay in.
        "/home/*/.local/share/docker/overlay2"
        "/home/*/.local/share/docker/image"
        "/home/*/.local/share/docker/buildkit"
        "/home/*/.local/share/docker/volumes/${anonymousVolume}"
        # Stable Diffusion: Python environments, cloned dependencies and base
        # checkpoints. Outputs, settings and locally trained models stay in.
        "/home/*/stable-diffusion-webui*/venv"
        "/home/*/stable-diffusion-webui*/repositories"
        "/home/*/stable-diffusion-webui*/models/Stable-diffusion"
        "node_modules"
        ".pnpm-store"
        ".next"
        # Browser and Electron caches inside otherwise wanted profiles.
        "/home/*/.config/**/Cache"
        "/home/*/.config/**/Code Cache"
        "/home/*/.config/**/GPUCache"
        "/home/*/.config/**/Service Worker/CacheStorage"
        "/var/lib/docker/volumes/${anonymousVolume}"
      ]
      ++ lib.concatMap (volume: [
        "/var/lib/docker/volumes/${volume}"
        "/home/*/.local/share/docker/volumes/${volume}"
      ]) cfg.disposableVolumes
      ++ cfg.exclude
      # A negation has to follow the pattern it undoes.
      ++ map (path: "!${path}") cfg.keep;

      extraBackupArgs = [
        "--one-file-system"
        "--exclude-caches"
        "--exclude-file=${checkoutMounts}"
      ];

      # The dump script handles its own failures; `||` covers it crashing
      # outright. Either way the snapshot is still written.
      backupPrepareCommand = ''
        DUMP_DIR=${dumpDir} FAILURES=${dumpFailures} ${lib.getExe dumpDatabases} \
          || echo "the dump step itself" >> ${dumpFailures}
        # Root may not even look at the mount ovnfs keeps on ~/checkouts, and
        # restic then calls the whole run incomplete. What agents change there
        # is in ~/.local/state/ovnfs, which is backed up. Any other mount root
        # cannot read still fails the run, and so does a path with characters
        # restic would expand: a pattern must never leave out more than this.
        ${lib.getExe' pkgs.util-linux "findmnt"} -rn -t fuse.ovnfs -o TARGET \
          | ${lib.getExe pkgs.gnugrep} -xE '/home/[A-Za-z0-9_-]+/[A-Za-z0-9_-]+' \
          > ${checkoutMounts} || true
      '';

      pruneOpts = [
        "--keep-daily 7"
        "--keep-weekly 4"
        "--keep-monthly 6"
      ];
      runCheck = true;

      # After the homelab's own 01:00 backups have started and before its
      # 05:00 mirror to B2. Persistent: a night the desktop was off is made up
      # at the next boot, whatever the mirror is doing then.
      timerConfig = {
        OnCalendar = "01:30";
        Persistent = true;
      };
    };

    systemd.services.restic-backups-desktop = {
      # The dumps come from running containers. On a catch-up run at boot
      # Docker would otherwise still be starting.
      after = [ "docker.service" ];
      wants = [ "docker.service" ];

      serviceConfig = {
        StateDirectory = "desktop-backup";
        # A catch-up run after a missed night happens while the desktop is in use.
        Nice = 10;
        IOSchedulingClass = "idle";

        # Runs after the snapshot, prune and check: a dump that failed must
        # not hide behind an otherwise successful run.
        ExecStart = lib.mkAfter [
          (pkgs.writeShellScript "desktop-backup-dump-result" ''
            if [ -s ${dumpFailures} ]; then
              echo "error: database dump failed for: $(${lib.getExe' pkgs.coreutils "paste"} -sd, ${dumpFailures})" >&2
              exit 1
            fi
          '')
          # Last, so only a complete run gets here. Failing to report one does
          # not make it a failed backup; the homelab's alert then fires.
          "-${marker} desktop"
        ];
      };

      # The shape of /var/lib/nixos-upgrade-status/status.json without its
      # revision, and read by the Quickshell bar the same way, so a failing or
      # missing backup is visible instead of silently leaving the last
      # snapshot to age.
      postStop = lib.mkAfter ''
        state=${stateDir}/status.json
        now=$(date +%s)
        last_success=$(${lib.getExe pkgs.jq} -r '.lastSuccessAt // 0' "$state" 2>/dev/null || echo 0)
        result=$SERVICE_RESULT
        error=""
        # Stopping a run by hand ends it with SERVICE_RESULT=success too.
        if [ "$result" = success ] && { [ "''${EXIT_CODE:-}" != exited ] || [ "''${EXIT_STATUS:-}" != 0 ]; }; then
          result=interrupted
        fi
        if [ "$result" = success ]; then
          last_success=$now
        else
          error=$(journalctl --no-pager -o cat _SYSTEMD_INVOCATION_ID="$INVOCATION_ID" \
            | grep -m1 -i -E '^(fatal|error):' | cut -c1-200 || true)
          [ -n "$error" ] || error="desktop backup ended with $SERVICE_RESULT (''${EXIT_CODE:-} ''${EXIT_STATUS:-})"
        fi
        ${lib.getExe pkgs.jq} -n \
          --arg result "$result" \
          --arg error "$error" \
          --argjson finishedAt "$now" \
          --argjson lastSuccessAt "$last_success" \
          '{result: $result, error: $error, finishedAt: $finishedAt, lastSuccessAt: $lastSuccessAt}' \
          > "$state.tmp"
        mv "$state.tmp" "$state"
      '';
    };
  };
}
