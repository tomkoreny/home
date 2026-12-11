#!/usr/bin/env bash
# Build the packages that move with each scheduled update, for the host of the
# platform this runs on. moving-packages.nix lists them and says why these.
set -euo pipefail

nix build --no-link --print-build-logs --impure --file "$(dirname "$0")/moving-packages.nix" packages
