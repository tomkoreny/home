# My NixOS and macOS desktops

I use one Nix flake to configure a Linux desktop and a Mac. The two machines
have different window managers and status bars, but I want the same shortcuts,
timers and task lists when I sit down at either one.

## Follow a timer through the setup

On Linux, I can open the launcher and type `timer 20m pasta`. The
[Quickshell bar](modules/home/quickshell-bar/) handles the input and shows the
countdown. The [timer service](modules/home/bar-backends/timer-backend.py)
keeps track of the time. On macOS, [SketchyBar](modules/home/sketchybar/)
uses that same Python code. Each machine keeps its own timers.

The [desktop widget guide](docs/widgets.md) covers the launcher, task lists,
notifications and media controls. The [theme guide](docs/theming.md) shows
how both bars get their colours from [one palette](lib/common/default.nix).

## Find a setting

- **Machines:** [NixOS on x86-64](systems/x86_64-linux/nixos/) and
  [nix-darwin on Apple silicon](systems/aarch64-darwin/macos/) define the
  system settings for each host.
- **User profiles:** [Home Manager profiles](homes/) choose the tools and
  desktop features each user gets. The [flake](flake.nix) also exposes them
  separately as `homeConfigurations`.
- **Window management:** [Hyprland](modules/home/hyprland/) handles Linux and
  [AeroSpace](modules/home/aerospace/) handles macOS. The
  [desktop notes](docs/desktop-setup.md) explain how the shortcuts fit my
  [split keyboard](https://github.com/tomkoreny/qmk_userspace).

If you’re borrowing a feature, start with its module rather than applying a
whole host configuration. The hosts assume my hardware, user accounts and
encrypted secrets.
