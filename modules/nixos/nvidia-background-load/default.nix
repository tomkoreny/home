# NixOS lists the NVIDIA modules in modules-load.d. systemd-modules-load runs
# ahead of sysinit.target and loads them in sequence, which took 3.3 s during
# which no ordinary service could start. Nothing needs the driver before the
# login session, so load it from a unit of its own that only greetd waits for.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.tomkoreny.nixos.nvidia-background-load;
  modules = [
    "nvidia"
    "nvidia_modeset"
    "nvidia_drm"
  ];
in
{
  options.tomkoreny.nixos.nvidia-background-load = {
    enable = lib.mkEnableOption "loading the NVIDIA kernel modules beside early boot rather than ahead of it";
  };

  config = lib.mkIf cfg.enable {
    environment.etc."modules-load.d/nixos.conf".source = lib.mkForce (
      pkgs.writeText "nixos.conf" ''
        ${lib.concatStringsSep "\n" (lib.subtractLists modules config.boot.kernelModules)}
      ''
    );

    # Connector names count across GPUs in registration order: the unused
    # amdgpu takes DP-1 and HDMI-A-1, which is why the monitors are DP-2,
    # HDMI-A-2 and DP-3 in the Hyprland config. udev loads amdgpu on its own
    # schedule, so make it come first explicitly.
    boot.extraModprobeConfig = ''
      softdep nvidia_drm pre: amdgpu
    '';

    systemd.services.nvidia-modules = {
      description = "Load the NVIDIA kernel modules";
      wantedBy = [ "multi-user.target" ];
      # Starts with the first units after switch-root and holds up nothing but
      # the login session. plymouthd crashes (SIGSEGV in hide_splash) when it
      # is told to quit while the driver takes over the console, so the boot
      # splash also quits only once the modules are in.
      unitConfig.DefaultDependencies = false;
      before = [
        "greetd.service"
        "plymouth-quit.service"
        "plymouth-quit-wait.service"
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${lib.getExe' pkgs.kmod "modprobe"} --all ${lib.concatStringsSep " " modules}";
      };
    };
  };
}
