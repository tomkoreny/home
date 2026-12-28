# Keeps Deadlock out of swap. Type checks and image builds on this desktop can
# fill all 31 GiB, and the kernel then swapped out 5 GiB of the running game
# (28 December 2026), which stuttered as it read them back.
#
# MemoryLow did not prevent that: with the multi-gen LRU, reclaim for the whole
# system passes over a protected cgroup once and then takes from it anyway
# (shrink_one in mm/vmscan.c, Linux 6.18). It does honour a cgroup's swap
# limit. The game's file cache can still be dropped, and if RAM and swap both
# run out, the OOM killer may pick the game.
{
  config,
  lib,
  ...
}:
let
  cfg = config.tomkoreny.nixos.deadlock-memory;
in
{
  options.tomkoreny.nixos.deadlock-memory.enable =
    lib.mkEnableOption "keeping Deadlock's memory out of swap";

  config = lib.mkIf cfg.enable {
    # Steam runs a game in app-steam-app<app ID>-<PID>.scope of the user's
    # manager, and systemd reads drop-ins for a name cut off at any dash.
    systemd.user.units."app-steam-app1422450-.scope" = {
      overrideStrategy = "asDropin";
      text = ''
        [Scope]
        MemorySwapMax=0
      '';
    };
  };
}
