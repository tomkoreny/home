{
  # Snowfall Lib provides a customized `lib` instance with access to your flake's library
  # as well as the libraries available from your flake's inputs.
  lib,
  # An instance of `pkgs` with your overlays and packages applied is also available.
  pkgs,
  # You also have access to your flake's inputs.
  inputs,
  # Additional metadata is provided by Snowfall Lib.
  namespace, # The namespace used for your flake, defaulting to "internal" if not set.
  # All other arguments come from the module system.
  config,
  ...
}:
let
  hyprlandPackage = inputs.hyprland.packages.${pkgs.stdenv.hostPlatform.system}.hyprland;
  desktopBarService = "quickshell-bar.service";
  cameraLauncherCommand = "qs -c tom-bar ipc call launcher cameras";
  clipboardLauncherCommand = "qs -c tom-bar ipc call launcher clipboard";
  todoManagerCommand = "qs -c tom-bar ipc call todos toggle";
  todoCaptureCommand = "qs -c tom-bar ipc call todos capture";
  agentsPanelCommand = "qs -c tom-bar ipc call panel toggle herdr";
  calendarPanelCommand = "qs -c tom-bar ipc call panel toggle clock";
  workManagerCommand = "qs -c tom-bar ipc call workTasks toggle";
  mpvAspectScript = pkgs.callPackage ./mpv-aspect.nix { };
  aspectTiling = pkgs.callPackage ./aspect-tiling.nix { };
  aspectToggleSplit = ''function() hl.dispatch(hl.dsp.layout("togglesplit")); hl.exec_cmd("${aspectTiling}/bin/hyprland-aspect-tiling --trigger") end'';
  hyprlandConfig =
    builtins.replaceStrings
      [
        "@desktopBarService@"
        "@cameraLauncherCommand@"
        "@clipboardLauncherCommand@"
        "@aspectToggleSplit@"
        "@agentsPanelCommand@"
        "@calendarPanelCommand@"
        "@workManagerCommand@"
        "@workTasksEnabled@"
      ]
      [
        desktopBarService
        cameraLauncherCommand
        clipboardLauncherCommand
        aspectToggleSplit
        agentsPanelCommand
        calendarPanelCommand
        workManagerCommand
        (if config.tomkoreny.bar-backends.workTasks.enable then "true" else "false")
      ]
      (builtins.readFile ./config/hyprland/main.lua);
  common = import ../../../lib/common { };
  fontFamily = (common.stylix.fonts pkgs inputs).sansSerif.name;
  oledIdle = pkgs.writeShellApplication {
    name = "oled-idle";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.ddcutil
      pkgs.jq
      pkgs.util-linux
    ];
    text = ''
      state="''${XDG_RUNTIME_DIR:?XDG_RUNTIME_DIR is unset}/tom-oled-idle-brightness"
      exec 9>"''${XDG_RUNTIME_DIR}/tom-oled-idle.lock"
      flock 9
      serials=(6D12YZ3 W6Z205100322 W6Z210400266)
      main_output=DP-2
      side_outputs=(HDMI-A-2 DP-3)

      call_idle() {
        ${pkgs.quickshell}/bin/qs -c tom-idle ipc call idle "$1" >/dev/null
      }
      set_dpms() {
        local dispatch
        if [[ -n "''${2:-}" ]]; then
          printf -v dispatch 'hl.dsp.dpms({ action = "%s", monitor = "%s" })' "$1" "$2"
        else
          printf -v dispatch 'hl.dsp.dpms({ action = "%s" })' "$1"
        fi
        "${hyprlandPackage}/bin/hyprctl" dispatch "$dispatch"
      }
      monitors_json() {
        "${hyprlandPackage}/bin/hyprctl" monitors -j
      }
      main_is_on() {
        monitors_json | jq -e --arg name "$main_output" 'any(.[]; .name == $name and .dpmsStatus)' >/dev/null
      }
      set_side_dpms() {
        local monitors output
        monitors="$(monitors_json)"
        for output in "''${side_outputs[@]}"; do
          # Hyprland applies an unmatched monitor selector to every output,
          # so only address side outputs that are connected.
          if jq -e --arg name "$output" 'any(.[]; .name == $name)' <<<"$monitors" >/dev/null; then
            set_dpms "$1" "$output"
          fi
        done
        # Any per-output DPMS off marks the whole compositor as off, and then
        # every key press or release (including the Super+L release) powers
        # all outputs back on. Re-asserting the main output clears that flag,
        # so only the saver's own wake path turns the side outputs back on.
        set_dpms on "$main_output"
      }


      capture_brightness() {
        [[ -e "$state" ]] && return 0
        tmp="$state.tmp.$$"
        : >"$tmp"
        for serial in "''${serials[@]}"; do
          if line="$(${pkgs.ddcutil}/bin/ddcutil getvcp 10 --brief --sn "$serial" 2>/dev/null)"; then
            read -r label code kind current _maximum <<<"$line"
            if [[ "$label" == VCP && "$code" == 10 && "$kind" == C && "$current" =~ ^[0-9]+$ ]]; then
              printf '%s %s\n' "$serial" "$current" >>"$tmp"
            fi
          fi
        done
        if [[ -s "$tmp" ]]; then
          mv "$tmp" "$state"
        else
          rm -f "$tmp"
          return 1
        fi
      }

      set_saved_brightness() {
        local fixed_value="''${1:-}"
        local failed=0
        local pids=()
        local serial saved value

        [[ -r "$state" ]] || return 0
        while read -r serial saved; do
          value="''${fixed_value:-$saved}"
          ${pkgs.ddcutil}/bin/ddcutil setvcp 10 "$value" --sn "$serial" >/dev/null 2>&1 &
          pids+=("$!")
        done <"$state"
        for pid in "''${pids[@]}"; do
          wait "$pid" || failed=1
        done
        return "$failed"
      }

      restore_brightness() {
        [[ -r "$state" ]] || return 0
        if set_saved_brightness; then
          rm -f "$state"
        else
          return 1
        fi
      }

      case "''${1:-}" in
        dim)
          # The saver watches for players that start without input from here on.
          call_idle dim || true
          capture_brightness
          set_saved_brightness 20
          ;;
        blank)
          call_idle blank
          # Input that does not enable DPMS (mouse motion) restarts the idle
          # stages after the full power-off stage; keep every output off then.
          if main_is_on; then
            set_side_dpms off
          fi
          ;;
        wake)
          # The side outputs are off only during the clock stage. After the
          # full power-off stage, only a key wakes the displays, through
          # Hyprland's key_press_enables_dpms.
          if main_is_on; then
            set_side_dpms on
          fi
          call_idle wake || true
          restore_brightness
          ;;
        dpms-off)
          call_idle blank || true
          set_dpms off
          ;;
        dpms-on)
          set_dpms on
          call_idle wake || true
          restore_brightness
          ;;
        *)
          echo "usage: oled-idle {dim|blank|wake|dpms-off|dpms-on}" >&2
          exit 2
          ;;
      esac
    '';
  };
  # hypridle uses input-only idle timers (see below), so each stage checks
  # Wayland idle inhibitors (mpv, browser video) here. A stage passes only once
  # no window has inhibited idle for its own timeout, which keeps the stages
  # counting from the end of playback as Hyprland's own inhibitor handling did.
  # The saver also calls it to notice players that start during the dim and
  # clock stages. Exit 1 means a window inhibits idle; 2 means Hyprland did not
  # answer.
  idleUninhibited = pkgs.writeShellApplication {
    name = "idle-uninhibited";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      stamp="''${XDG_RUNTIME_DIR:?XDG_RUNTIME_DIR is unset}/tom-idle-inhibited"
      clients="$("${hyprlandPackage}/bin/hyprctl" clients -j)" || exit 2
      inhibitors="$(jq '[.[] | select(.inhibitingIdle)] | length' <<<"$clients")" || exit 2
      if ((inhibitors > 0)); then
        touch "$stamp"
        exit 1
      fi
      [[ ! -e "$stamp" ]] || (($(date +%s) - $(stat -c %Y "$stamp") >= ''${1:?usage: idle-uninhibited SECONDS}))
    '';
  };
  mediaControl = pkgs.writeShellApplication {
    name = "media-control";
    runtimeInputs = [ pkgs.playerctl ];
    text = ''
      shim="mpv.JellyfinMPVShim"
      status="$(playerctl --player="$shim" status 2>/dev/null || true)"

      if [[ "$status" == Playing || "$status" == Paused ]]; then
        exec playerctl --player="$shim" "$@"
      fi

      exec playerctl --ignore-player="$shim" "$@"
    '';
  };
  idleShell = pkgs.replaceVars ./idle.qml {
    inherit fontFamily;
    oledIdle = lib.getExe oledIdle;
    idleUninhibited = lib.getExe idleUninhibited;
  };
  # The OLED idle helpers address Tom's seat0 monitors by serial and output
  # name. Other users get neither them nor hypridle.
  isTom = config.home.username == common.user.name;
in
{
  config = lib.mkIf (pkgs.stdenv.hostPlatform.isLinux && config.tomkoreny.desktop.enable) {
    wayland.windowManager.hyprland = {
      enable = true; # enable Hyprland
      systemd.enableXdgAutostart = true; # enable HyprlandAutostart
      configType = "lua";
      extraConfig = hyprlandConfig;
      package = inputs.hyprland.packages.${pkgs.stdenv.hostPlatform.system}.hyprland;
      systemd.enable = false;
    };

    # Hyprpaper, Hypridle, and the OLED saver (the last two Tom-only) are
    # managed by user services.
    # UWSM activates graphical-session.target; the compositor callback starts
    # only units which are intentionally tied to this Hyprland session.
    home.packages = [
      pkgs.hyprpaper
      pkgs.quickshell
      mediaControl
      aspectTiling

      # Programs referenced by binds in main.lua
      pkgs.nautilus # Super+E file manager
      pkgs.playerctl # media keys
      pkgs.brightnessctl # brightness keys

      # Proofread the current selection and rewrite it with Czech diacritics.
      # Reads the highlighted text (Wayland primary selection), sends it through
      # the already-authenticated `claude` CLI, then types the corrected text
      # back over the selection. Bound to Super+D in main.lua.
      (pkgs.writeShellScriptBin "diacritics-fix" ''
        set -uo pipefail

        sel="$(${pkgs.wl-clipboard}/bin/wl-paste --primary --no-newline 2>/dev/null || true)"
        if [ -z "$sel" ]; then
          ${pkgs.libnotify}/bin/notify-send "Diacritics" "No text selected."
          exit 0
        fi

        ${pkgs.libnotify}/bin/notify-send -t 1500 "Diacritics" "Proofreading…"

        prompt='Add correct Czech diacritics to the following text and fix obvious typos and spelling. Output ONLY the corrected text, with no commentary, explanations, or surrounding quotes. Preserve line breaks, punctuation and capitalization.'
        fixed="$(printf '%s' "$sel" | claude -p "$prompt" 2>/dev/null || true)"
        fixed="''${fixed%$'\n'}"

        if [ -z "$fixed" ]; then
          ${pkgs.libnotify}/bin/notify-send "Diacritics" "No result — is the claude CLI logged in?"
          exit 1
        fi

        ${pkgs.wtype}/bin/wtype -- "$fixed"
      '')
    ]
    ++ lib.optionals isTom [
      pkgs.hypridle
      oledIdle
    ];

    xdg.configFile."quickshell/tom-idle/shell.qml" = lib.mkIf isTom { source = idleShell; };
    xdg.configFile."mpv/scripts/hyprland-aspect.lua".source = mpvAspectScript;
    # Jellyfin starts external mpv with its own --config-dir.
    xdg.configFile."jellyfin-mpv-shim/scripts/hyprland-aspect.lua".source = mpvAspectScript;

    systemd.user.services.hyprland-aspect-tiling = {
      Unit = {
        Description = "Automatic playback aspect fitting in Hyprland dwindle";
        PartOf = [ "graphical-session.target" ];
        After = [ "graphical-session-pre.target" ];
      };
      Service = {
        ExecStart = "${aspectTiling}/bin/hyprland-aspect-tiling";
        Restart = "on-failure";
        RestartSec = 2;
      };
      Install.WantedBy = [ "graphical-session.target" ];
    };
    # Lua config reloads retain existing dispatcher callbacks. Rebind Quickshell
    # shortcuts explicitly after Home Manager changes the linked config so the
    # running compositor picks up new commands without a logout.
    home.activation.refreshLauncherBindings = lib.mkIf (config.home.username == common.user.name) (
      lib.hm.dag.entryAfter [ "linkGeneration" ] ''
        if [[ -n "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]] \
          && ${hyprlandPackage}/bin/hyprctl version >/dev/null 2>&1; then
          run ${hyprlandPackage}/bin/hyprctl eval ${lib.escapeShellArg ''hl.unbind("SUPER + J")''}
          run ${hyprlandPackage}/bin/hyprctl eval ${lib.escapeShellArg ''hl.bind("SUPER + J", ${aspectToggleSplit})''}
          run ${hyprlandPackage}/bin/hyprctl eval ${lib.escapeShellArg ''hl.unbind("SUPER + U")''}
          run ${hyprlandPackage}/bin/hyprctl eval ${lib.escapeShellArg ''hl.bind("SUPER + U", hl.dsp.exec_cmd("${cameraLauncherCommand}"))''}
          run ${hyprlandPackage}/bin/hyprctl eval ${lib.escapeShellArg ''hl.unbind("SUPER + SHIFT + V")''}
          run ${hyprlandPackage}/bin/hyprctl eval ${lib.escapeShellArg ''hl.bind("SUPER + SHIFT + V", hl.dsp.exec_cmd("${clipboardLauncherCommand}"))''}
          run ${hyprlandPackage}/bin/hyprctl eval ${lib.escapeShellArg ''hl.unbind("SUPER + T")''}
          run ${hyprlandPackage}/bin/hyprctl eval ${lib.escapeShellArg ''hl.bind("SUPER + T", hl.dsp.exec_cmd("${todoManagerCommand}"))''}
          run ${hyprlandPackage}/bin/hyprctl eval ${lib.escapeShellArg ''hl.unbind("SUPER + SHIFT + T")''}
          run ${hyprlandPackage}/bin/hyprctl eval ${lib.escapeShellArg ''hl.bind("SUPER + SHIFT + T", hl.dsp.exec_cmd("${todoCaptureCommand}"))''}
          run ${hyprlandPackage}/bin/hyprctl eval ${lib.escapeShellArg ''hl.unbind("SUPER + H")''}
          run ${hyprlandPackage}/bin/hyprctl eval ${lib.escapeShellArg ''hl.bind("SUPER + H", hl.dsp.exec_cmd("${agentsPanelCommand}"))''}
          run ${hyprlandPackage}/bin/hyprctl eval ${lib.escapeShellArg ''hl.unbind("SUPER + K")''}
          run ${hyprlandPackage}/bin/hyprctl eval ${lib.escapeShellArg ''hl.bind("SUPER + K", hl.dsp.exec_cmd("${calendarPanelCommand}"))''}
          run ${hyprlandPackage}/bin/hyprctl eval ${lib.escapeShellArg ''hl.unbind("SUPER + W")''}
          ${lib.optionalString config.tomkoreny.bar-backends.workTasks.enable ''
            run ${hyprlandPackage}/bin/hyprctl eval ${lib.escapeShellArg ''hl.bind("SUPER + W", hl.dsp.exec_cmd("${workManagerCommand}"))''}
          ''}
        fi
      ''
    );

    systemd.user.services.quickshell-idle = lib.mkIf isTom {
      Unit.Description = "Quickshell OLED idle surface";
      Service = {
        ExecStart = "${pkgs.quickshell}/bin/qs -c tom-idle";
        Restart = "on-failure";
        RestartSec = 1;
      };
    };

    services.hyprpaper.enable = true;
    services.hypridle.enable = isTom;
    services.hypridle.settings = lib.mkIf isTom {
      general = {
        after_sleep_cmd = "${oledIdle}/bin/oled-idle dpms-on";
        ignore_dbus_inhibit = false;
        # Hyprland restarts inhibitor-aware idle timers, and reports a resume,
        # whenever any window maps, unmaps or takes focus. Steam's notification
        # toasts did that every few minutes and woke the saver with nobody at
        # the desk. Input-only timers restart on real input alone; D-Bus and
        # systemd inhibitors still apply, and idle-uninhibited covers Wayland
        # inhibitors.
        ignore_wayland_inhibit = true;
        # This remains a visual OLED saver rather than an authenticated lock.
        lock_cmd = "${oledIdle}/bin/oled-idle blank";
      };

      listener =
        map
          (
            listener:
            listener
            // {
              condition_cmd = "${idleUninhibited}/bin/idle-uninhibited ${toString listener.timeout}";
              condition_retry = 10;
            }
          )
          [
            {
              timeout = 120;
              on-timeout = "${oledIdle}/bin/oled-idle dim";
              on-resume = "${oledIdle}/bin/oled-idle wake";
            }
            {
              # Side outputs go off here; the saver powers every output off ten
              # minutes later.
              timeout = 300;
              on-timeout = "${oledIdle}/bin/oled-idle blank";
              on-resume = "${oledIdle}/bin/oled-idle wake";
            }
            {
              # Backstop in case the Quickshell saver is not running.
              timeout = 900;
              on-timeout = "${oledIdle}/bin/oled-idle dpms-off";
            }
          ];
    };
  };
}
