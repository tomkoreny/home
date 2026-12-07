{ inputs, pkgs, ... }:
let
  hyprlandPackages = inputs.hyprland.packages.${pkgs.stdenv.hostPlatform.system};
in
{
  programs.hyprland = {
    enable = true;
    withUWSM = true;
    # The Hyprland flake's own NixOS module did nothing here but default these
    # two to its builds, and the flake dropped the module in December 2026: it
    # is an assertion that fails now, which kept every lock update from
    # validating for twelve days. nixpkgs' module would otherwise take
    # nixpkgs' Hyprland, older than the one modules/home/hyprland runs and
    # configures (the same flake package).
    package = hyprlandPackages.hyprland;
    portalPackage = hyprlandPackages.xdg-desktop-portal-hyprland;
  };
}
