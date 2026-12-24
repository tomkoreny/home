# A script for activation steps that own a few keys of a JSON file an app writes
# itself: it merges the JSON in $2 into the file $1 (created when missing),
# keeping every other key. A file jq can't read is left alone, with a warning.
{ lib, pkgs }:
pkgs.writeShellScript "merge-json" ''
  set -uo pipefail
  current=$(cat "$1" 2>/dev/null || echo '{}')
  if merged=$(${lib.getExe pkgs.jq} --argjson owned "$2" '. * $owned' <<< "$current"); then
    printf '%s\n' "$merged" > "$1.tmp" && mv "$1.tmp" "$1"
  else
    echo "merge-json: $1 is not JSON; left as it is" >&2
  fi
''
