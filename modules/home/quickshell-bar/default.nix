{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.tomkoreny.quickshell-bar;
  common = import ../../../lib/common { };
  fontFamily = (common.stylix.fonts pkgs inputs).sansSerif.name;
  backends = config.tomkoreny.bar-backends;
  herdrPackage = inputs.herdr.packages.${pkgs.stdenv.hostPlatform.system}.default;
  aspectTiling = pkgs.callPackage ../hyprland/aspect-tiling.nix { };
  providerLogoSources = import ../bar-backends/provider-logos.nix pkgs;
  providerLogos = pkgs.runCommand "quickshell-provider-logos" { } ''
    mkdir -p "$out"
    substitute ${providerLogoSources.anthropic} "$out/anthropic.svg" \
      --replace-fail currentColor "#ffffff"
    substitute ${providerLogoSources.openai} "$out/openai.svg" \
      --replace-fail currentColor "#ffffff"
  '';
  appIcons = {
    "betterbird" = ./icons/betterbird.svg;
    "com.mitchellh.ghostty" = ./icons/ghostty.svg;
    "counter-strike 2" = ./icons/counter-strike.svg;
    "datagrip" = ./icons/datagrip.svg;
    "de.feschber.lanmouse" = ./icons/lan-mouse.svg;
    "dev.zed.zed" = ./icons/zed.svg;
    "discord" = ./icons/discord.svg;
    "element-desktop" = ./icons/element.svg;
    "helium-browser" = ./icons/helium.svg;
    "htop" = ./icons/htop.svg;
    "io.github.benjamimgois.goverlay" = ./icons/goverlay.svg;
    "io.github.c9dev.penguinmail" = ./icons/penguin-mail.svg;
    "jellyfin-mpv-shim" = ./icons/jellyfin.svg;
    "nvim" = ./icons/neovim.svg;
    "org.gnome.nautilus" = ./icons/files.svg;
    "org.kicad.kicad" = ./icons/kicad.svg;
    "org.openrgb.openrgb" = ./icons/openrgb.svg;
    "org.prismlauncher.prismlauncher" = ./icons/prismlauncher.svg;
    "org.remmina.remmina" = ./icons/remmina.svg;
    "slack" = ./icons/slack.svg;
    "so.stencil.tern" = ./icons/tern.svg;
    "steam" = ./icons/steam.svg;
    "teams-for-linux" = ./icons/teams.svg;
    "tesseract-matrix" = ./icons/tesseract.svg;
    "webstorm" = ./icons/webstorm.svg;
  };
  profileIcon = relative: "${config.home.profileDirectory}/share/icons/hicolor/${relative}";
  dataIcon = relative: "${config.xdg.dataHome}/icons/hicolor/${relative}";
  launcherIconOverrides = builtins.toJSON {
    "betterbird" = profileIcon "128x128/apps/betterbird.png";
    "datagrip" = profileIcon "scalable/apps/datagrip.svg";
    "de.feschber.lanmouse" = profileIcon "scalable/apps/de.feschber.LanMouse.svg";
    "dev.zed.zed" = profileIcon "512x512/apps/zed.png";
    "discord" = profileIcon "256x256/apps/discord.png";
    "com.mitchellh.ghostty" = profileIcon "512x512/apps/com.mitchellh.ghostty.png";
    "element-desktop" = profileIcon "512x512/apps/element.png";
    "jellyfin-mpv-shim" = profileIcon "256x256/apps/jellyfin-mpv-shim.png";
    "helium-browser" = dataIcon "256x256/apps/helium.png";
    "kvantummanager" =
      "${pkgs.kdePackages.qtstyleplugin-kvantum}/share/icons/hicolor/scalable/apps/kvantum.svg";
    "nvim" = profileIcon "128x128/apps/nvim.png";
    "org.gnome.nautilus" = profileIcon "scalable/apps/org.gnome.Nautilus.svg";
    "org.gnome.seahorse.application" = profileIcon "scalable/apps/org.gnome.seahorse.Application.svg";
    "org.kicad.bitmap2component" = profileIcon "scalable/apps/bitmap2component.svg";
    "org.kicad.eeschema" = profileIcon "scalable/apps/eeschema.svg";
    "org.kicad.gerbview" = profileIcon "scalable/apps/gerbview.svg";
    "org.kicad.kicad" = profileIcon "128x128/apps/kicad.png";
    "org.kicad.pcbcalculator" = profileIcon "scalable/apps/pcbcalculator.svg";
    "org.kicad.pcbnew" = profileIcon "scalable/apps/pcbnew.svg";
    "org.prismlauncher.prismlauncher" = profileIcon "scalable/apps/org.prismlauncher.PrismLauncher.svg";
    "org.remmina.remmina" = profileIcon "scalable/apps/org.remmina.Remmina.svg";
    "slack" = profileIcon "512x512/apps/slack.png";
    "teams-for-linux" = profileIcon "512x512/apps/teams-for-linux.png";
    "webstorm" = profileIcon "scalable/apps/webstorm.svg";
  };

  launcherClipboard = pkgs.writeShellApplication {
    name = "launcher-clipboard";
    runtimeInputs = [
      pkgs.cliphist
      pkgs.coreutils
      pkgs.imagemagick
      pkgs.jq
      pkgs.wl-clipboard
    ];
    text = ''
      cache_dir="''${XDG_RUNTIME_DIR:?}/quickshell-clipboard-thumbnails"

      valid_id() {
        case "$1" in
          ""|*[!0-9]*) return 1 ;;
        esac
      }

      case "''${1:-}" in
        list)
          rm -rf -- "$cache_dir"
          install -d -m 700 "$cache_dir"
          cliphist list | jq --arg cache "$cache_dir" -Rsc '
            split("\n")
            | map(
                select(length > 0)
                | capture("^(?<id>[0-9]+)\\t(?<preview>.*)$")
                | .image = (.preview | startswith("[[ binary data"))
                | .thumbnail = ($cache + "/" + .id + ".png")
              )
          '
          ;;
        copy)
          id="''${2:-}"
          valid_id "$id"
          cliphist decode "$id" | wl-copy
          ;;
        thumbnail)
          id="''${2:-}"
          valid_id "$id"
          install -d -m 700 "$cache_dir"
          target="$cache_dir/$id.png"
          if [[ ! -f "$target" ]]; then
            temporary="$target.tmp.$$"
            trap 'rm -f -- "$temporary"' EXIT
            cliphist decode "$id" \
              | magick - -auto-orient -thumbnail '192x128>' -strip "png:$temporary"
            mv -- "$temporary" "$target"
            trap - EXIT
          fi
          printf '%s\n' "$target"
          ;;
        *)
          echo "usage: launcher-clipboard list|copy ID|thumbnail ID" >&2
          exit 2
          ;;
      esac
    '';
  };
  arctisHelper = pkgs.writeTextFile {
    name = "arctis";
    executable = true;
    destination = "/bin/arctis";
    text =
      builtins.replaceStrings
        [
          "#!/usr/bin/env python3"
          "@fontRegular@"
          "@fontBold@"
        ]
        [
          "#!${pkgs.python3.withPackages (ps: [ ps.pillow ])}/bin/python3"
          "${pkgs.terminus_font_ttf}/share/fonts/truetype/TerminusTTF.ttf"
          "${pkgs.terminus_font_ttf}/share/fonts/truetype/TerminusTTF-Bold.ttf"
        ]
        (builtins.readFile ./arctis.py);
  };
  workNotify = pkgs.writeShellApplication {
    name = "work-task-notify";
    runtimeInputs = [
      pkgs.libnotify
      pkgs.xdg-utils
    ];
    text = ''
      action="$(notify-send --app-name="Work tasks" \
        --action=default=Open --wait -- "Assigned to you" "''${1:?task title}")"
      if [[ "$action" == default ]]; then
        xdg-open "''${2:?task URL}"
      fi
    '';
  };
  launcherAiConfig = pkgs.writeText "launcher-ai-config.yml" ''
    advisor:
      enabled: false
  '';

  launcherAi = pkgs.writeShellApplication {
    name = "launcher-ai";
    text = ''
      state_dir=${lib.escapeShellArg "${config.xdg.stateHome}/quickshell-ai"}
      omp=${lib.escapeShellArg (lib.getExe config.programs.omp.package)}
      uwsm=${lib.escapeShellArg (lib.getExe pkgs.uwsm)}
      ghostty=${lib.escapeShellArg (lib.getExe pkgs.ghostty)}
      env=${lib.escapeShellArg (lib.getExe' pkgs.coreutils "env")}

      mkdir -p -- "$state_dir"
      case "''${1:-}" in
        ask)
          question="''${2:?question is required}"
          exec "$omp" \
            --mode json \
            --thinking low \
            --no-tools \
            --config ${lib.escapeShellArg launcherAiConfig} \
            --no-rules \
            --no-skills \
            --no-extensions \
            --no-title \
            --max-time 45 \
            --session-dir "$state_dir" \
            --cwd ${lib.escapeShellArg config.home.homeDirectory} \
            --allow-home \
            --system-prompt ${lib.escapeShellArg "You are a concise general-purpose assistant. Answer the user's question directly in plain text. Use short paragraphs or bullets when helpful."} \
            -p -- "$question" </dev/null
          ;;
        resume)
          session="''${2:?session id is required}"
          exec "$env" \
            -u HERDR_ENV \
            -u HERDR_SOCKET_PATH \
            -u HERDR_WORKSPACE_ID \
            -u HERDR_TAB_ID \
            -u HERDR_PANE_ID \
            "$uwsm" app -- "$ghostty" -e "$omp" \
              --session-dir "$state_dir" \
              --cwd ${lib.escapeShellArg config.home.homeDirectory} \
              --allow-home \
              --resume "$session"
          ;;
        *)
          echo "usage: launcher-ai ask QUESTION|resume SESSION_ID" >&2
          exit 2
          ;;
      esac
    '';
  };

  themeVars = {
    inherit fontFamily;
    accent = common.stylix.accent;
    accentSurface = common.stylix.accentWithAlpha "#" "33";
    border = common.stylix.accentWithAlpha "#" "66";
    cardSurface = "#f21e1e2e";
    muted = "#f38ba8";
    surface = "#f2181825";
    text = "#cdd6f4";
    subdued = "#a6adc8";
  };
  # The popups lie on the same sheet of glass as the panels (Look.qml), in Qt's
  # #AARRGGBB.
  glassVars = themeVars // {
    border = "#24e3e8fb";
    muted = "#ff97b2";
    subdued = "#b4bcdc";
    surface = "#1ae3e8fb";
    text = "#e3e8fb";
  };
  sheet = "#d1141222";
  shell = pkgs.replaceVars ./shell.qml {
    outputs = builtins.toJSON cfg.outputs;
    primaryOutput = builtins.toJSON cfg.primaryOutput;
    videoStatusOutput = builtins.toJSON cfg.videoStatusOutput;
    headsetFallbackSink = builtins.toJSON cfg.headsetFallbackSink;
    workTasksEnabled = builtins.toJSON backends.workTasks.enable;
    workProviderLabel = builtins.toJSON backends.workTasks.label;
    herdr = lib.getExe herdrPackage;
    hyprctl = lib.getExe' config.wayland.windowManager.hyprland.package "hyprctl";
    omp = lib.getExe config.programs.omp.package;
    qs = "${pkgs.quickshell}/bin/qs";
  };
  videoBarPolicy = pkgs.replaceVars ./VideoBarPolicy.qml {
    aspectController = lib.getExe' aspectTiling "hyprland-aspect-tiling";
  };
  look = pkgs.replaceVars ./Look.qml { inherit (themeVars) accent fontFamily; };
  desktopBar = pkgs.replaceVars ./DesktopBar.qml {
    workProviderLabel = builtins.toJSON backends.workTasks.label;
    qs = "${pkgs.quickshell}/bin/qs";
  };
  workspaceStrip = pkgs.replaceVars ./WorkspaceStrip.qml {
    # Window classes, where the launcher's list has desktop entries.
    appIcons = builtins.toJSON (
      appIcons
      // {
        "cc.etke.komai" = ./icons/komai.svg;
        "helium" = ./icons/helium.svg;
      }
    );
  };
  aiUsageIndicator = pkgs.replaceVars ./AiUsageIndicator.qml {
    anthropicLogo = "${providerLogos}/anthropic.svg";
    openaiLogo = "${providerLogos}/openai.svg";
  };
  hoverPopover = pkgs.replaceVars ./HoverPopover.qml (
    (builtins.removeAttrs glassVars [
      "accentSurface"
      "cardSurface"
      "muted"
      "subdued"
      "surface"
    ])
    // {
      opaqueSurface = sheet;
    }
  );
  trayIcon = pkgs.replaceVars ./TrayIcon.qml {
    accent = themeVars.accent;
    steamIcon = appIcons.steam;
    jellyfinIcon = appIcons.jellyfin-mpv-shim;
    komaiIcon = ./icons/komai.svg;
    penguinMailIcon = ./icons/penguin-mail.svg;
    tesseractIcon = ./icons/tesseract.svg;
    inherit fontFamily;
  };
  trayMenu = pkgs.replaceVars ./TrayMenu.qml (
    (builtins.removeAttrs glassVars [
      "cardSurface"
      "muted"
    ])
    // {
      surface = sheet;
    }
  );
  launcher = pkgs.replaceVars ./Launcher.qml (
    (builtins.removeAttrs themeVars [ "muted" ])
    // {
      uwsm = lib.getExe pkgs.uwsm;
      qalc = lib.getExe pkgs.libqalculate;
      wlCopy = lib.getExe' pkgs.wl-clipboard "wl-copy";
      iconOverrides = launcherIconOverrides;
      customIcons = builtins.toJSON appIcons;
    }
  );
  launcherData = pkgs.replaceVars ./LauncherData.qml {
    camera = "/run/current-system/sw/bin/unifi-cam";
    clipboardHelper = lib.getExe launcherClipboard;
    herdr = lib.getExe herdrPackage;
    herdrView = "${config.home.profileDirectory}/bin/herdr-view";
    launcherAi = lib.getExe launcherAi;
  };
  timerService = pkgs.replaceVars ./TimerService.qml {
    timerHelper = lib.getExe backends.helpers.timer;
    notifySend = lib.getExe pkgs.libnotify;
    pwPlay = lib.getExe' pkgs.pipewire "pw-play";
    timerSound = "${pkgs.sound-theme-freedesktop}/share/sounds/freedesktop/stereo/alarm-clock-elapsed.oga";
  };
  volumePopup = pkgs.replaceVars ./VolumePopup.qml (
    (builtins.removeAttrs glassVars [ "cardSurface" ])
    // {
      opaqueSurface = sheet;
      pavucontrol = lib.getExe pkgs.pavucontrol;
    }
  );
  headsetSettingsPopup = pkgs.replaceVars ./HeadsetSettingsPopup.qml (
    (builtins.removeAttrs glassVars [ "cardSurface" ])
    // {
      opaqueSurface = sheet;
    }
  );
  barPanel = pkgs.replaceVars ./BarPanel.qml (
    (builtins.removeAttrs glassVars [
      "cardSurface"
      "surface"
    ])
    // {
      field = "#1ae3e8fb";
      barPanels = lib.getExe backends.helpers.panels;
    }
  );
  headsetService = pkgs.replaceVars ./HeadsetService.qml {
    arctisHelper = lib.getExe arctisHelper;
  };
  unitStatusService = pkgs.replaceVars ./UnitStatusService.qml {
    cat = lib.getExe' pkgs.coreutils "cat";
    ghostty = lib.getExe pkgs.ghostty;
    # The system unit's journal reader; the bar module itself stays host-agnostic.
    journalctl = "/run/current-system/sw/bin/journalctl";
    notifySend = lib.getExe pkgs.libnotify;
    uwsm = lib.getExe pkgs.uwsm;
  };
  systemUsageService = pkgs.replaceVars ./SystemUsageService.qml {
    cat = lib.getExe' pkgs.coreutils "cat";
    ghostty = lib.getExe pkgs.ghostty;
    htop = lib.getExe pkgs.htop;
    python = lib.getExe pkgs.python3;
    usageHelper = "${./system-usage.py}";
    uwsm = lib.getExe pkgs.uwsm;
  };
  agentService = pkgs.replaceVars ./AgentService.qml {
    barPanels = lib.getExe backends.helpers.panels;
  };
  appointmentService = pkgs.replaceVars ./AppointmentService.qml {
    barPanels = lib.getExe backends.helpers.panels;
  };
  homelabAlertService = pkgs.replaceVars ./HomelabAlertService.qml {
    barPanels = lib.getExe backends.helpers.panels;
  };
  connectionService = pkgs.replaceVars ./ConnectionService.qml {
    ping = lib.getExe' pkgs.iputils "ping";
    ip = lib.getExe' pkgs.iproute2 "ip";
  };
  weatherService = pkgs.replaceVars ./WeatherService.qml {
    weatherFile = "${config.xdg.cacheHome}/bar-backends/weather.json";
  };
  todoService = pkgs.replaceVars ./TodoService.qml {
    todoHelper = lib.getExe backends.helpers.notion;
    xdgOpen = lib.getExe' pkgs.xdg-utils "xdg-open";
  };
  todoPanel = pkgs.replaceVars ./TodoPanel.qml (
    (builtins.removeAttrs themeVars [ "cardSurface" ])
    // {
      primaryOutput = cfg.primaryOutput;
    }
  );
  todoManager = pkgs.replaceVars ./TodoManager.qml (
    themeVars
    // {
      todoHelper = lib.getExe backends.helpers.notion;
      xdgOpen = lib.getExe' pkgs.xdg-utils "xdg-open";
    }
  );
  workTaskService = pkgs.replaceVars ./WorkTaskService.qml {
    workHelper = "${backends.helpers.work}/bin/work-tasks";
    workNotify = lib.getExe workNotify;
    xdgOpen = lib.getExe' pkgs.xdg-utils "xdg-open";
  };
  workTaskManager = pkgs.replaceVars ./WorkTaskManager.qml themeVars;
in
{
  options.tomkoreny.quickshell-bar = {
    enable = lib.mkEnableOption "the Quickshell desktop bar";

    outputs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Monitor connectors that host Quickshell bars";
    };

    primaryOutput = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "Monitor connector that hosts the status cluster";
    };

    videoStatusOutput = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "Bar output receiving status controls while a sole aspect-benefiting video hides the primary bar; empty disables this mode";
    };

    headsetFallbackSink = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "PipeWire sink node name that becomes the default while the Arctis Pro Wireless headset is powered off; empty disables switching";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = pkgs.stdenv.hostPlatform.isLinux;
        message = "The Quickshell bar is currently Linux-only.";
      }
      {
        assertion = cfg.outputs != [ ];
        message = "tomkoreny.quickshell-bar.outputs must contain at least one output.";
      }
      {
        assertion = lib.elem cfg.primaryOutput cfg.outputs;
        message = "tomkoreny.quickshell-bar.primaryOutput must be one of its outputs.";
      }
      {
        assertion =
          cfg.videoStatusOutput == ""
          || (cfg.videoStatusOutput != cfg.primaryOutput && lib.elem cfg.videoStatusOutput cfg.outputs);
        message = "videoStatusOutput must be a different configured bar output.";
      }
    ];

    tomkoreny.bar-backends.enable = true;

    home.packages = [ pkgs.quickshell ];

    xdg.configFile = {
      "quickshell/tom-bar/shell.qml".source = shell;
      "quickshell/tom-bar/DesktopBar.qml".source = desktopBar;
      "quickshell/tom-bar/VideoBarPolicy.qml".source = videoBarPolicy;
      "quickshell/tom-bar/WorkspaceStrip.qml".source = workspaceStrip;
      "quickshell/tom-bar/AiUsageIndicator.qml".source = aiUsageIndicator;
      "quickshell/tom-bar/HoverPopover.qml".source = hoverPopover;
      "quickshell/tom-bar/TrayArea.qml".source = ./TrayArea.qml;
      "quickshell/tom-bar/TrayIcon.qml".source = trayIcon;
      "quickshell/tom-bar/TrayMenu.qml".source = trayMenu;
      "quickshell/tom-bar/OverlayController.qml".source = ./OverlayController.qml;
      "quickshell/tom-bar/Launcher.qml".source = launcher;
      "quickshell/tom-bar/LauncherData.qml".source = launcherData;
      "quickshell/tom-bar/NotificationCard.qml".source = ./NotificationCard.qml;
      "quickshell/tom-bar/Notifications.qml".source = ./Notifications.qml;
      "quickshell/tom-bar/TimerService.qml".source = timerService;
      "quickshell/tom-bar/HeadsetService.qml".source = headsetService;
      "quickshell/tom-bar/HeadsetAudioSwitch.qml".source = ./HeadsetAudioSwitch.qml;
      "quickshell/tom-bar/HeadsetDisplayFeed.qml".source = ./HeadsetDisplayFeed.qml;
      "quickshell/tom-bar/UnitStatusService.qml".source = unitStatusService;
      "quickshell/tom-bar/SystemUsageService.qml".source = systemUsageService;
      "quickshell/tom-bar/SystemUsageIndicator.qml".source = ./SystemUsageIndicator.qml;
      "quickshell/tom-bar/AgentService.qml".source = agentService;
      "quickshell/tom-bar/BarPanel.qml".source = barPanel;
      "quickshell/tom-bar/HeadsetSettingsPopup.qml".source = headsetSettingsPopup;
      "quickshell/tom-bar/VolumePopup.qml".source = volumePopup;
      "quickshell/tom-bar/TodoService.qml".source = todoService;
      "quickshell/tom-bar/TodoPanel.qml".source = todoPanel;
      "quickshell/tom-bar/TodoManager.qml".source = todoManager;
      "quickshell/tom-bar/WorkTaskService.qml".source = workTaskService;
      "quickshell/tom-bar/WorkTaskManager.qml".source = workTaskManager;
      "quickshell/tom-bar/AgentDots.qml".source = ./AgentDots.qml;
      "quickshell/tom-bar/AlertPill.qml".source = ./AlertPill.qml;
      "quickshell/tom-bar/AppointmentService.qml".source = appointmentService;
      "quickshell/tom-bar/Capsule.qml".source = ./Capsule.qml;
      "quickshell/tom-bar/CapsuleButton.qml".source = ./CapsuleButton.qml;
      "quickshell/tom-bar/CaptureService.qml".source = ./CaptureService.qml;
      "quickshell/tom-bar/CentreIsland.qml".source = ./CentreIsland.qml;
      "quickshell/tom-bar/ConnectionService.qml".source = connectionService;
      "quickshell/tom-bar/Gauge.qml".source = ./Gauge.qml;
      "quickshell/tom-bar/GraphicsCardService.qml".source = ./GraphicsCardService.qml;
      "quickshell/tom-bar/HomelabAlertService.qml".source = homelabAlertService;
      "quickshell/tom-bar/Look.qml".source = look;
      "quickshell/tom-bar/MediaService.qml".source = ./MediaService.qml;
      "quickshell/tom-bar/NotificationHistory.qml".source = ./NotificationHistory.qml;
      "quickshell/tom-bar/Pulse.qml".source = ./Pulse.qml;
      "quickshell/tom-bar/PulseHold.qml".source = ./PulseHold.qml;
      "quickshell/tom-bar/RollingText.qml".source = ./RollingText.qml;
      "quickshell/tom-bar/ShapeOrNumber.qml".source = ./ShapeOrNumber.qml;
      "quickshell/tom-bar/UnreadService.qml".source = ./UnreadService.qml;
      "quickshell/tom-bar/WeatherService.qml".source = weatherService;
    };

    systemd.user.services.quickshell-bar = {
      Unit = {
        Description = "Quickshell desktop bar";
        Wants = [ "sops-nix.service" ];
        After = [ "sops-nix.service" ];
      };
      Service = {
        ExecStart = "${pkgs.quickshell}/bin/qs -c tom-bar";
        Restart = "on-failure";
        RestartSec = 1;
      };
    };
  };
}
