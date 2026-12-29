{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.tomkoreny.sky-wallpaper;
  shell = pkgs.replaceVars ./shell.qml {
    outputs = builtins.toJSON cfg.outputs;
    weatherFile = builtins.toJSON "${config.xdg.cacheHome}/bar-backends/weather.json";
  };
  sky = pkgs.runCommand "tom-sky" { } ''
    mkdir -p "$out"
    cp ${shell} "$out/shell.qml"
    cp ${./SkyWindow.qml} "$out/SkyWindow.qml"
    cp ${./Landscape.qml} "$out/Landscape.qml"
    cp ${./Weather.qml} "$out/Weather.qml"
    ln -s ${./scenes} "$out/scenes"
    qsb=${pkgs.qt6.qtshadertools}/bin/qsb
    # Match the built-in Qt Quick vertex shader, including OpenGL ES on NVIDIA.
    "$qsb" --glsl "100 es,120,150" -o "$out/landscape.frag.qsb" ${./landscape.frag}
    "$qsb" --glsl "150,300 es" -o "$out/weather.vert.qsb" ${./weather.vert}
    "$qsb" --glsl "150,300 es" -o "$out/weather.frag.qsb" ${./weather.frag}
  '';
in
{
  options.tomkoreny.sky-wallpaper = {
    enable = lib.mkEnableOption "sun and weather wallpaper for Hyprland";
    outputs = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.enum [
          "left"
          "centre"
          "right"
        ]
      );
      default = { };
      description = "Part of the panorama to show on each Wayland output connector.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = pkgs.stdenv.hostPlatform.isLinux;
        message = "The sky wallpaper needs Wayland on Linux.";
      }
      {
        assertion = cfg.outputs != { };
        message = "tomkoreny.sky-wallpaper.outputs must name at least one display.";
      }
    ];

    home.packages = [ pkgs.quickshell ];
    xdg.configFile."quickshell/tom-sky".source = sky;
    systemd.user.services.quickshell-sky = {
      Unit = {
        Description = "Quickshell sun and weather wallpaper";
        PartOf = [ "graphical-session.target" ];
        After = [ "graphical-session-pre.target" ];
      };
      Service = {
        ExecStart = "${pkgs.quickshell}/bin/qs -c tom-sky";
        Restart = "on-failure";
        RestartSec = 2;
      };
      Install.WantedBy = [ "graphical-session.target" ];
    };
  };
}
