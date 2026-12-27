# A script that records in MinIO that a backup is complete: `backup-marker JOB`
# writes the current time to <bucket>/last-success/JOB, beside the restic
# repository, which ignores it. The homelab alerts on the age of that marker
# (homelab-services: clusters/proxmox-lab/proxmox/backup-metrics). The age of
# the newest snapshot would not do, because restic writes one even when it
# could not read some files.
#
# The MinIO credentials come from the environment, as they do for restic:
# AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY, or AWS_SHARED_CREDENTIALS_FILE.
{
  pkgs,
  lib,
  endpoint,
  bucket,
}:
pkgs.writeShellScript "backup-marker" ''
  export RCLONE_CONFIG=/dev/null
  export RCLONE_S3_PROVIDER=Minio RCLONE_S3_ENDPOINT=${lib.escapeShellArg endpoint}
  export RCLONE_S3_ENV_AUTH=true RCLONE_S3_NO_CHECK_BUCKET=true
  ${lib.getExe' pkgs.coreutils "date"} -u +%FT%TZ | ${lib.getExe pkgs.rclone} rcat ":s3:${bucket}/last-success/$1"
''
