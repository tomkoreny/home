{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
# Data backends shared by the desktop bars: the Quickshell bar on Linux and
# the SketchyBar port on macOS render the same Notion todos, work tasks, timers
# and Tern agents, so the helper executables and their secrets live here and
# each bar only consumes `config.tomkoreny.bar-backends.helpers`. panels.py
# describes the panels both open from their items.
let
  cfg = config.tomkoreny.bar-backends;
  inherit (pkgs.stdenv.hostPlatform) isDarwin;
  profileBin = name: "${config.home.profileDirectory}/bin/${name}";
  notionTodoAssigneeId = "c3045b6d-8e81-4f7a-a5fe-ebf07f041fef";

  timerHelper = pkgs.writeTextFile {
    name = "quickshell-timer";
    executable = true;
    destination = "/bin/quickshell-timer";
    text = builtins.replaceStrings [ "#!/usr/bin/env python3" ] [ "#!${pkgs.python3}/bin/python3" ] (
      builtins.readFile ./timer-backend.py
    );
  };

  notionTodoHelper = pkgs.writeTextFile {
    name = "notion-todos";
    executable = true;
    destination = "/bin/notion-todos";
    text =
      builtins.replaceStrings
        [
          "#!/usr/bin/env python3"
          "/run/secrets/notion-todos"
          "@notion-todos-assignee-id@"
        ]
        [
          "#!${pkgs.python3}/bin/python3"
          config.sops.secrets.notion-todos.path
          notionTodoAssigneeId
        ]
        (builtins.readFile ./notion-todos.py);
  };

  workConfig = pkgs.writeText "work-tasks-config.json" (
    builtins.toJSON {
      inherit (cfg.workTasks) provider baseUrl label;
      tokenFile = if cfg.workTasks.enable then config.sops.secrets.work-tasks.path else "";
    }
  );
  workTaskHelper = pkgs.runCommand "work-tasks" { nativeBuildInputs = [ pkgs.makeWrapper ]; } ''
    mkdir -p "$out/lib/work-tasks" "$out/bin"
    substitute ${./work-tasks.py} "$out/lib/work-tasks/work-tasks.py" \
      --replace-fail '@workConfig@' '${workConfig}'
    cp ${./mantis_tasks.py} "$out/lib/work-tasks/mantis_tasks.py"
    makeWrapper ${pkgs.python3}/bin/python3 "$out/bin/work-tasks" \
      --add-flags "$out/lib/work-tasks/work-tasks.py"
  '';

  # Counts Tern's agents as {"working":n,"blocked":n,"idle":n}, or prints them
  # one by one with --list, and prints nothing while Tern is not running;
  # asking never starts it. The windows are
  # asked first: only they know which agents wait for an answer, and they list
  # those on other machines too. With every window closed that list is empty,
  # while the session daemon still knows which of its own agents work.
  ternAgentsHelper = pkgs.writeShellApplication {
    name = "tern-agents";
    runtimeInputs = [ pkgs.jq ];
    text = ''
      tern=${config.home.profileDirectory}/bin/tern
      agents="$("$tern" agents --all-windows --json 2>/dev/null)" || exit 0
      if [[ "$agents" == "[]" ]]; then
        agents="$("$tern" inspect --json 2>/dev/null | jq '[
          .panes[]
          | select(.omp_session_file != null and .exited == null)
          | {pane, title, cwd, state: (if .working then "working" else "idle" end)}
        ]')" || exit 0
      fi
      if [[ "''${1:-}" == --list ]]; then
        jq --compact-output 'map({
          window: (.window // ""), pane, title, cwd, state, alert: (.alert // false), host: (.host // 0)
        })' <<<"$agents"
        exit
      fi
      jq --compact-output '
        def count($state): map(select(.state == $state)) | length;
        {working: count("working"), blocked: count("waiting_input"), idle: count("idle")}
      ' <<<"$agents"
    '';
  };

  # Brings an app's window forward on Hyprland, or starts the app.
  showWindow = pkgs.writeShellApplication {
    name = "show-window";
    runtimeInputs = [
      config.wayland.windowManager.hyprland.package
      pkgs.jq
      pkgs.util-linux
      pkgs.uwsm
    ];
    text = ''
      class="''${1:?window class}"
      program="''${2:?program}"
      if hyprctl clients -j | jq --exit-status --arg class "$class" 'any(.class == $class)' >/dev/null; then
        hyprctl dispatch "hl.dsp.focus({ window = \"class:^$class$\" })"
      else
        setsid --fork uwsm app -- "$program" >/dev/null 2>&1
      fi
    '';
  };

  # The Herdr app's and Tern's programs through the profile, so a version bump
  # does not rebuild the panels.
  panelsConfig = pkgs.writeText "bar-panels-config.json" (
    builtins.toJSON {
      notion = lib.getExe notionTodoHelper;
      work = lib.optionalString cfg.workTasks.enable "${workTaskHelper}/bin/work-tasks";
      workLabel = cfg.workTasks.label;
      timer = lib.getExe timerHelper;
      omp = lib.getExe config.programs.omp.package;
      herdr = lib.getExe inputs.herdr.packages.${pkgs.stdenv.hostPlatform.system}.default;
      herdrView = profileBin "herdr-view";
      hc = lib.optionalString config.tomkoreny.herdr-app.enable (profileBin "hc");
      herdrApp = lib.optionalString config.tomkoreny.herdr-app.enable (profileBin "herdr-app");
      # macOS has no runtime directory, so herdr-core keeps its socket with its
      # state there.
      coreSocket =
        if isDarwin then
          "${config.xdg.stateHome}/herdr-core/default/default.sock"
        else
          "$XDG_RUNTIME_DIR/herdr-core/default.sock";
      tern = lib.optionalString config.tomkoreny.tern.enable (profileBin "tern");
      ternAgents = lib.optionalString config.tomkoreny.tern.enable (lib.getExe ternAgentsHelper);
      openUrl = [ (if isDarwin then "/usr/bin/open" else lib.getExe' pkgs.xdg-utils "xdg-open") ];
      showHerdrApp =
        if isDarwin then
          [
            "/usr/bin/open"
            "-b"
            "dev.herdr.app"
          ]
        else
          [
            (lib.getExe showWindow)
            "herdr-app"
            (profileBin "herdr-app")
          ];
      showTern =
        if isDarwin then
          [
            "/usr/bin/open"
            "-b"
            "so.stencil.tern"
          ]
        else
          [
            (lib.getExe showWindow)
            "so.stencil.tern"
            (profileBin "tern")
          ];
    }
  );
  # The macOS bar runs these every second or two, so the module is compiled
  # here; unchecked, as the store's timestamps would make it look outdated.
  panels =
    pkgs.runCommand "bar-panels"
      {
        nativeBuildInputs = [ pkgs.makeWrapper ];
        meta.mainProgram = "bar-panels";
      }
      ''
        mkdir -p "$out/lib/bar-panels" "$out/bin"
        substitute ${./panels.py} "$out/lib/bar-panels/panels.py" --replace-fail '@config@' '${panelsConfig}'
        ${pkgs.python3}/bin/python3 -m compileall -q --invalidation-mode unchecked-hash "$out/lib/bar-panels"
        makeWrapper ${pkgs.python3}/bin/python3 "$out/bin/bar-panels" \
          --add-flags "$out/lib/bar-panels/panels.py"
      '';
in
{
  options.tomkoreny.bar-backends = {
    enable = lib.mkEnableOption "the Notion todo, work task, timer and Tern agent helpers behind the desktop bars";

    workTasks = {
      enable = lib.mkEnableOption "independent provider-backed work tasks";
      provider = lib.mkOption {
        type = lib.types.enum [ "mantisbt" ];
        default = "mantisbt";
        description = "Work task provider adapter";
      };
      baseUrl = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "HTTPS root URL of the work task provider";
      };
      label = lib.mkOption {
        type = lib.types.str;
        default = "Work provider";
        description = "Provider name shown in the work count tooltip";
      };
      sopsFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "SOPS-encrypted JSON containing the personal API token under token";
      };
    };

    helpers = lib.mkOption {
      type = lib.types.attrsOf lib.types.package;
      readOnly = true;
      description = "Helper executables (timer, notion, work, ternAgents, panels) for bar frontends to call";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = !cfg.workTasks.enable || cfg.workTasks.sopsFile != null;
        message = "Work tasks require a SOPS-encrypted token file.";
      }
      {
        assertion = !cfg.workTasks.enable || lib.hasPrefix "https://" cfg.workTasks.baseUrl;
        message = "Work tasks require an HTTPS provider base URL.";
      }
    ];

    tomkoreny.bar-backends.helpers = {
      timer = timerHelper;
      notion = notionTodoHelper;
      work = workTaskHelper;
      ternAgents = ternAgentsHelper;
      inherit panels;
    };

    sops.secrets.notion-todos = {
      sopsFile = ../../../secrets/notion/todos.json;
      format = "binary";
      mode = "0400";
    };
    sops.secrets.work-tasks = lib.mkIf cfg.workTasks.enable {
      sopsFile = cfg.workTasks.sopsFile;
      format = "json";
      key = "token";
      mode = "0400";
    };

    home.packages = [
      timerHelper
      notionTodoHelper
    ]
    ++ lib.optional cfg.workTasks.enable workTaskHelper;
  };
}
