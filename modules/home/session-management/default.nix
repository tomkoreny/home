{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  herdrPackage = inputs.herdr.packages.${pkgs.stdenv.hostPlatform.system}.default;
  useCore = config.tomkoreny.herdr-app.enable;
  continuumPlugin = pkgs.tmuxPlugins.continuum;
  mux = pkgs.writeShellApplication {
    name = "mux";
    runtimeInputs = [ pkgs.tmux ];
    text = ''
      session="''${1:-main}"

      case "$session" in
        list|ls)
          exec tmux list-sessions
          ;;
      esac

      if [[ ! "$session" =~ ^[A-Za-z0-9_.-]+$ ]]; then
        echo "usage: mux [SESSION|list]" >&2
        echo "session names may contain letters, numbers, dots, dashes, and underscores" >&2
        exit 2
      fi

      if [[ -n "''${TMUX:-}" ]]; then
        if ! tmux has-session -t "=$session" 2>/dev/null; then
          tmux new-session -d -s "$session"
        fi
        exec tmux switch-client -t "=$session"
      fi

      exec tmux new-session -A -s "$session"
    '';
  };
  # Herdr focus is session-global: every full client attached to a session
  # renders the same workspace, so a second Ghostty window running plain
  # `herdr` only mirrors the first (confirmed for 0.8.2; the changelog calls
  # per-client independent navigation "not yet" supported). Direct terminal
  # attach is the only way to view one server-owned pane of the same session
  # independently; this opens a new Ghostty window doing exactly that. With
  # no argument it offers a wofi picker over every pane in the session.
  #
  # The HERDR_* variables are unset inside the new window so the attach runs
  # as a fresh client instead of inheriting this pane's nested-launch guard.
  herdrView = pkgs.writeShellApplication {
    name = "herdr-view";
    runtimeInputs = [ pkgs.jq ] ++ lib.optional pkgs.stdenv.hostPlatform.isLinux pkgs.util-linux;
    text = ''
      herdr=${lib.getExe herdrPackage}

      panes() {
        "$herdr" api snapshot | jq -r '
          .result.snapshot as $s
          | ($s.workspaces | map({key: .workspace_id, value: .label}) | from_entries) as $ws
          | $s.panes[]
          | [.pane_id, ($ws[.workspace_id] // .workspace_id), .agent // "-", .terminal_title_stripped // ""]
          | @tsv'
      }

      if [[ $# -eq 0 && -n "''${WAYLAND_DISPLAY:-}" ]] && command -v wofi >/dev/null 2>&1; then
        choice=$(panes | wofi --dmenu --prompt "herdr pane" || true)
        [[ -n "$choice" ]] || exit 0
        set -- "''${choice%%''$'\t'*}"
      fi

      if [[ $# -eq 0 || "$1" == list ]]; then
        echo "usage: herdr-view [--takeover] PANE_ID|TERMINAL_ID" >&2
        echo >&2
        echo "panes in the default session:" >&2
        panes >&2
        exit 2
      fi

      extra=()
      if [[ "$1" == --takeover ]]; then
        extra+=(--takeover)
        shift
      fi
      target="''${1:?usage: herdr-view [--takeover] PANE_ID|TERMINAL_ID}"

      # `agent attach` resolves pane targets like w2:p1; `terminal attach`
      # takes raw term_* ids. The agent *type* (e.g. "omp") is not a target.
      subcommand=(agent attach)
      if [[ "$target" == term_* ]]; then
        subcommand=(terminal attach)
      fi

      window=(
        ghostty -e
        env -u HERDR_ENV -u HERDR_SOCKET_PATH
        -u HERDR_WORKSPACE_ID -u HERDR_TAB_ID -u HERDR_PANE_ID
        "$herdr" "''${subcommand[@]}" "$target" "''${extra[@]}"
      )

      if command -v uwsm >/dev/null 2>&1 && [[ -n "''${WAYLAND_DISPLAY:-}" ]]; then
        window=(uwsm app -- "''${window[@]}")
      fi
      ${lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
        # setsid (pinned util-linux) detaches the window from this pane so the
        # launcher returns immediately and a closed pane never takes the viewer
        # down with it. `uwsm app` alone stays foreground until the window closes.
        exec setsid --fork "''${window[@]}" >/dev/null 2>&1
      ''}
      exec "''${window[@]}"
    '';
  };
  # The omp-tab-janitor timer (below) parks an unfinished OMP session by exiting
  # OMP and running this in its pane: the session title, when it was last
  # active and what is still open, then Enter resumes that same session.
  # Ctrl+C or Ctrl+D leaves a plain shell. A parked pane costs a shell, not
  # an OMP process.
  ompResumePrompt = pkgs.writeShellApplication {
    name = "omp-resume-prompt";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      note=""
      if [[ "''${1:-}" == "--note" ]]; then
        note=''${2:-}
        shift 2
      fi
      session=''${1:?usage: omp-resume-prompt [--note TEXT] SESSION_FILE}
      if [[ ! -f "$session" ]]; then
        echo "omp-resume-prompt: $session does not exist" >&2
        exit 1
      fi

      # Tell herdr-core to restore the prompt, not a bare shell, after a reboot.
      # OSC 7577 belongs to this shell until Enter replaces it with OMP.
      if [[ -n "''${OSC7577_TOKEN:-}" ]]; then
        ${pkgs.python3}/bin/python3 - "$session" <<'PY'
      import base64, hashlib, os, sys, time
      argv = ",".join(base64.b64encode(arg.encode()).decode() for arg in ("omp-resume-prompt", sys.argv[1]))
      body = f"pid={os.getppid()}:time={int(time.time())}:argv={argv}"
      mac = hashlib.sha256((body + ":" + os.environ["OSC7577_TOKEN"]).encode()).hexdigest()
      print(f"\033]7577;{body}:mac={mac}\033\\", end="")
      PY
      fi

      # One pass over the session file: the latest title and the timestamp of
      # the last user or assistant message.
      IFS=$'\t' read -r title last < <(jq -rRn '
        reduce (inputs | fromjson?) as $e ({};
          if ($e.type == "title" or $e.type == "title_change") and (($e.title // "") != "") then .title = $e.title
          elif $e.type == "message" and (($e.message.role // "") | IN("user", "assistant")) then .last = $e.timestamp
          else . end)
        | [.title // "Untitled OMP session", .last // ""]
        | @tsv' "$session")
      when="an unknown time ago"
      if [[ -n "$last" ]]; then
        when=$(date -d "$last" '+%a %-d %b %H:%M')
      fi
      cols=80
      if size=$(stty size 2>/dev/null); then
        cols=''${size#* }
      fi

      printf '\e]2;⏸ %s\a\e[H\e[2J' "$title"
      printf '\n  \e[1m%s\e[0m\n\n  Parked to free memory. Last active %s.\n' "$title" "$when"
      if [[ -n "$note" ]]; then
        printf '\n'
        fold -s -w $((cols > 24 ? cols - 4 : 20)) <<<"$note" | while IFS= read -r line; do
          printf '  %s\n' "$line"
        done
      fi
      printf '\n  \e[2mEnter\e[0m resume this session   \e[2mCtrl+C\e[0m shell\n'
      read -rs _ || exit 0
      printf '\e[H\e[2J'
      exec omp --resume "$session"
    '';
  };
in
{
  # Keep tmux and mux installed as a fallback while Herdr is being evaluated.
  home.packages = [
    herdrPackage
    mux
    herdrView
    ompResumePrompt
  ];

  # OMP has no reliable screen fallback in Herdr; its lifecycle extension is
  # authoritative for working/idle state and must track the Herdr package.
  # The OMP agent directory is populated by Home Manager's linkGeneration
  # phase. On a fresh host it does not exist at writeBoundary yet, and Herdr
  # deliberately refuses to create an unknown agent directory.
  home.activation.herdrOmpIntegration = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
    if [[ -d "$HOME/.omp/agent" ]]; then
      run ${lib.getExe herdrPackage} integration install omp
    fi
  '';

  # Package-manager updates do not replace Herdr's running servers. Use its
  # local handoff command only after configuration and integrations are ready.
  # Handoff is experimental and version-gated by the helper. Failures are
  # reported, never followed by a stop/restart that would kill pane processes.
  home.activation.herdrHandoff = lib.hm.dag.entryAfter [ "herdrOmpIntegration" "herdrConfig" ] ''
    run ${pkgs.python3}/bin/python3 ${./herdr-handoff.py} ${lib.getExe herdrPackage}
  '';

  # Herdr follows the host terminal's light/dark appearance and sends agent
  # completion notifications through the system notification service.
  #
  # The config file cannot be a read-only store symlink: Herdr writes it itself
  # (onboarding sets `onboarding`, and `herdr config reset-keys` rewrites the
  # whole file). Reconcile only repo-owned keys in place and leave everything
  # else untouched. `[theme.custom]` remains unused because its overrides apply
  # across both light and dark flavors.
  home.activation.herdrConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run ${pkgs.python3}/bin/python3 ${./herdr-theme.py} \
      "''${XDG_CONFIG_HOME:-$HOME/.config}/herdr/config.toml"
  '';

  # The desktop app owns a different server from the Herdr TUI. Check its
  # local terminals hourly and park after 24h without closing or renaming
  # tabs. TUI accounts keep their daily triage and retry on late login.
  systemd.user = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
    services.omp-tab-janitor = {
      Unit.Description =
        if useCore then
          "Park idle OMP sessions in the Herdr app"
        else
          "Close finished and park stale OMP sessions in Herdr";
      Service = {
        # Not oneshot: systemd only reruns a long-running service type on
        # RestartForceExitStatus.
        Type = "exec";
        ExecStart =
          if useCore then
            "${pkgs.python3}/bin/python3 ${../herdr-app/omp-resume.py} hc --park-idle"
          else
            "${pkgs.python3}/bin/python3 ${./omp-tab-janitor.py}";
        # A user unit does not inherit the login shell PATH.
        Environment = [ "PATH=${config.home.profileDirectory}/bin:/run/current-system/sw/bin" ];
        Nice = 10;
        RuntimeMaxSec = "2h";
        # Exit 75: no Herdr server is running. Herdr starts with the first
        # terminal, which is after the catch-up run of a day the desktop was
        # off at 04:30. That is not a failure; try again until it is there.
        SuccessExitStatus = 75;
        RestartForceExitStatus = 75;
        RestartSec = "15min";
      };
    };
    timers.omp-tab-janitor = {
      Unit.Description = "OMP session cleanup in Herdr";
      Timer = {
        OnCalendar = if useCore then "hourly" else "*-*-* 04:30";
        Persistent = true;
      };
      Install.WantedBy = [ "timers.target" ];
    };
  };

  programs.tmux = {
    enable = true;
    sensibleOnTop = true;
    baseIndex = 1;
    clock24 = true;
    escapeTime = 10;
    historyLimit = 100000;
    keyMode = "vi";
    mouse = true;
    # Store path rather than a per-user profile path, so it works for any user.
    shell = "${pkgs.bashInteractive}/bin/bash";
    terminal = "tmux-256color";

    plugins = with pkgs.tmuxPlugins; [
      resurrect
      {
        plugin = continuumPlugin;
        extraConfig = ''
          set -g @continuum-restore 'on'
          set -g @continuum-save-interval '10'
        '';
      }
    ];

    extraConfig = ''
      # Clear stale namespace wrappers retained by long-running tmux servers.
      set -g default-command ""

      # Keep window numbering compact and preserve true-colour applications.
      set -g renumber-windows on
      set -g set-clipboard on
      set -g extended-keys on
      set -as terminal-features ',xterm-ghostty:RGB'

      # Use process-aware tmux names, then pass the active one through to
      # Ghostty's native window title. Idle shells show their working directory;
      # full-screen applications may provide a more useful pane title.
      set -wg allow-rename off
      set -wg allow-set-title on
      set -wg automatic-rename on
      set -wg automatic-rename-format '#{?pane_in_mode,[tmux],#{?#{==:#{pane_current_command},bash},#{b:pane_current_path},#{?#{==:#{s/ *$//:pane_title},},#{pane_current_command},#{s/ *$//:pane_title}}}}#{?pane_dead,[dead],}'
      set -g set-titles on
      set -g set-titles-string '#{?#{==:#S,main},,#S · }#W'

      # A quiet, palette-driven status line: session at the left, windows in the
      # centre, and only useful context at the right. ANSI palette slots come
      # from Stylix, so this follows the Ghostty theme without hard-coded colors.
      set -g status-position bottom
      set -g status-interval 5
      set -g status-justify absolute-centre
      set -g status-style 'bg=default,fg=colour7'
      set -g status-left-length 30
      set -g status-left '#[fg=colour4,bold] 󰆍 #S #[fg=colour8,nobold]│'
      set -g status-right-length 80
      set -g status-right '#(${continuumPlugin}/share/tmux-plugins/continuum/scripts/continuum_save.sh)#[fg=colour0,bg=colour3,bold]#{?client_prefix, PREFIX ,}#[fg=colour8,bg=default,nobold]#{?window_zoomed_flag,󰊓  ,}󰉋 #{b:pane_current_path}  #[fg=colour4]󰥔 #[fg=colour7]%H:%M '
      set -wg window-status-separator ""
      set -wg window-status-format '#[fg=colour8] #I #[fg=colour7]#W#[fg=colour3]#{?window_bell_flag, 󰂞,}#[fg=colour4]#{?window_activity_flag, •,} '
      set -wg window-status-current-format '#[fg=colour4,bg=default]#[fg=colour0,bg=colour4,bold] #I #W#{?window_zoomed_flag, 󰊓,} #[fg=colour4,bg=default,nobold]'
    '';
  };

  # Where the Herdr app is set up it owns workspaces, so Ghostty opens a plain
  # login shell. Accounts without the app keep the Herdr TUI as Ghostty's
  # command: Herdr owns workspaces and process lifetime there, and Ghostty is
  # only the renderer. Extra windows onto the same session go through
  # `herdr-view` (see above); plain windows mirror by design. tmux remains
  # available through `mux`.
  programs.ghostty = {
    enable = true;
    package = null;
    systemd.enable = false;
    enableBashIntegration = true;
    settings.command = lib.mkIf (!config.tomkoreny.herdr-app.enable) (lib.getExe herdrPackage);
  };
}
