# The packages that move with each scheduled update and that a host would
# otherwise be the first to build: the NixOS desktop's for an x86_64-linux
# `system`, the Mac's for aarch64-darwin. build-moving.sh builds `packages`
# for the platform it runs on, check-chat-mod.sh loads `chatMod.mod` in
# `chatMod.app` on the Mac, and the macOS workflow (darwin-build.yml)
# evaluates both for the Mac on Linux, to tell whether each has passed
# before.
#
# Building the whole system is not practical on a hosted runner: the desktop's
# closure is ~40 GiB and a fresh runner would compile thousands of derivations
# (NVIDIA driver, JetBrains, ...) every hour; the Mac's is 2,300 derivations
# to build and 24 GiB to fetch, on a runner with 14 GB of disk. What breaks in
# practice is narrower:
# - source-built flake inputs that change with every lock update and are in no
#   binary cache: omp (a stale native-addon stamp left every host failing to
#   upgrade in September 2026) and herdr;
# - the packages behind the release pins and rolling downloads in
#   bump-pins.py, which are cheap downloads or small builds, and which have a
#   hash per platform: a pin can fetch on Linux and not on macOS;
# - the Steam skin from modules/home/steam-theme, which follows upstream's
#   branch and fails to build when upstream renames a variable it overrides
#   (Linux only);
# - the herdr-chat mod from modules/home/herdr-app, whose Linux build loads
#   it in the Herdr app and fails when a bumped app no longer accepts it
#   (Linux only: on macOS its build is a copy of the same files, and
#   check-chat-mod.sh does the loading, keyed apart from the packages so a
#   bump of the mod alone rebuilds none of them).
# Everything is taken from the host configuration so overrides and `follows`
# match exactly what the hosts build.
{
  system ? builtins.currentSystem,
  flake ? builtins.getFlake (toString ../..),
}:
let
  inherit (flake.inputs.nixpkgs) lib;
  linux = system == "x86_64-linux";
  host = if linux then flake.nixosConfigurations.nixos else flake.darwinConfigurations.macos;
  tom = host.config.home-manager.users.tom;
  fromHome =
    name:
    lib.findFirst (p: lib.getName p == name)
      (throw "${name} is no longer in the home.packages of tom on ${system}; update moving-packages.nix")
      tom.home.packages;
  packagesBeforeOmp = [
    flake.inputs.herdr.packages.${system}.default
    tom.tomkoreny.tern.abkitPackage
  ]
  ++ lib.optionals linux [
    tom.xdg.dataFile."Steam/millennium/themes/adwaita-stylix".source
    tom.tomkoreny.herdr-app.chatPackage
  ]
  ++ map fromHome (
    [
      "betterbird"
      "komai"
      "tesseract-matrix"
      "penguin-mail"
      "herdr-app"
      "herdr-core"
      "tern"
      "ovnfs"
    ]
    ++ (
      if linux then
        [
          "helium-browser"
          "orca-ide"
          "jellyfin-mpv-shim"
          "moshi-hook"
          "flectar-mail"
        ]
      else
        [ "mtplx" ]
    )
  );
in
{
  inherit packagesBeforeOmp;
  packages = [ tom.programs.omp.package ] ++ packagesBeforeOmp;

  chatMod = {
    mod = tom.tomkoreny.herdr-app.chatPackage;
    app = fromHome "herdr-app";
  };
}
