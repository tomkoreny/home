# A script for activation steps that own a few keys of a JSON file an app writes
# itself: it merges the JSON in $2 into the file $1 (created when missing),
# keeping every other key. A file that can't be read, or that jq can't parse, is
# left alone, with a warning.
{ lib, pkgs }:
pkgs.writeShellScript "merge-json" ''
  set -uo pipefail
  jq=${lib.getExe pkgs.jq}
  if [[ ! -e "$1" ]]; then
    merged=$("$jq" -n --argjson owned "$2" '$owned')
  else
    # -e: an empty file gives no output, which is a failure too.
    merged=$("$jq" -e --argjson owned "$2" '. * $owned' "$1")
  fi
  if [[ $? -eq 0 ]]; then
    printf '%s\n' "$merged" > "$1.tmp" && mv "$1.tmp" "$1"
  else
    echo "merge-json: can't read $1 as JSON; left as it is" >&2
  fi
''
