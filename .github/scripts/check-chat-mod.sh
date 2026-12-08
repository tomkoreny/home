#!/usr/bin/env bash
# Load the herdr-chat mod once in the Mac's build of the Herdr app, as
# `herdr-app check` does for any mod. macOS only.
#
# On Linux the mod's own Nix build runs this check
# (modules/home/herdr-app/chat.nix). On macOS it does not: `herdr-app check`
# hands the check to a launchd job in the caller's GUI session, a Nix build
# user has none, and the fallback the app then takes hung in one of two
# builds. The account a hosted macOS runner works under has that session, and
# so has a person at the Mac, so the check runs here, outside the build, with
# the app and the mod that the Mac's configuration names.
set -euo pipefail

built() {
  nix build --no-link --print-out-paths --impure --expr "
    let
      flake = builtins.getFlake (toString ./.);
      lib = flake.inputs.nixpkgs.lib;
      tom = flake.darwinConfigurations.macos.config.home-manager.users.tom;
    in
    $1"
}
chat=$(built 'tom.tomkoreny.herdr-app.chatPackage')
app=$(built 'lib.findFirst (p: lib.getName p == "herdr-app")
  (throw "herdr-app is no longer in the home.packages of tom on macOS; update check-chat-mod.sh")
  tom.home.packages')

# The app writes its type files beside a mod it loads, and the store is
# read-only.
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cp -R "$chat/mods/herdr-chat" "$dir/herdr-chat"
chmod -R u+w "$dir/herdr-chat"

# A check that never returns has to fail the run, not hold a runner for six
# hours: in a Nix build it once printed nothing for 78 minutes. macOS ships no
# `timeout`, so perl's alarm ends the app after five minutes, and the shell
# reports the signal (exit 142). Upstream measured 152 seconds for a first
# check on a busy Mac (herdrdev/herdr-app#1716).
perl -e 'alarm shift; exec @ARGV or die "exec: $!\n"' 300 "$app/bin/herdr-app" check "$dir/herdr-chat"
