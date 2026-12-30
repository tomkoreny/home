#!/usr/bin/env bash
# Build the packages that move with each scheduled update, for the host of the
# platform this runs on. moving-packages.nix lists them and says why these.
#
# OMP comes last, on its own: compiling it takes 9 GB of memory, Tesseract 4.4
# and Komai 3.5, and all three at once exhausted GitHub's 16 GB Linux runner,
# which was then lost without an error (December 2026).
set -euo pipefail

for attr in packagesBeforeOmp packages; do
  nix build --no-link --print-build-logs --impure --file "$(dirname "$0")/moving-packages.nix" "$attr"
done
