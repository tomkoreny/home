# Coding-agent policy for OMP, Claude Code, and Codex.
#
# Three kinds of file live here:
#   agent/RULES.md          sticky rules, re-attached near the current turn so
#                           they keep their hold in a long conversation
#   agent/rules/*.md        TTSR rules: a regex match on the model's own output
#                           stream aborts the turn and regenerates it, so the
#                           violating sentence or edit never lands. Test one
#                           without a model call: `omp ttsr test --source text '<snippet>'`
#   agent/skills/*/SKILL.md workflow protocols the agent pulls in on demand,
#                           also reachable interactively as /skill:<name>
#
# OMP writes session state, SQLite databases, and its credential vault. Herdr
# manages its own lifecycle extension; custom extensions are declared beside it
# below rather than modifying Herdr's generated file.
#
# Every module under modules/home/ is shared with terka@nixos via
# home-manager.sharedModules, so this one is scoped to tom.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  common = import ../../../lib/common { };
  ompPackage = import ../packages/omp.nix { inherit inputs lib pkgs; };
  ompWithHindsight = pkgs.writeShellScriptBin "omp" ''
    set -eu
    token_file=${lib.escapeShellArg config.sops.secrets.hindsight-api-token.path}
    if [[ ! -r "$token_file" ]]; then
      echo "omp: Hindsight API token is unavailable at $token_file" >&2
      exit 1
    fi
    export HINDSIGHT_API_TOKEN
    HINDSIGHT_API_TOKEN="$(${pkgs.coreutils}/bin/cat "$token_file")"
    # OMP refuses to emit images inside herdr because it cannot tell whether
    # the attached client renders Kitty graphics. Herdr does (its
    # `terminal.kitty_graphics` defaults to true) and Ghostty is the outer
    # terminal on both hosts, so opt in explicitly.
    if [[ -n "''${HERDR_PANE_ID:-}" ]]; then
      export PI_FORCE_IMAGE_PROTOCOL="''${PI_FORCE_IMAGE_PROTOCOL:-kitty}"
    fi
    ${lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
      # A herdr server first started over SSH hands every pane an SSH-login
      # environment without WAYLAND_DISPLAY, so headed Chromium and the
      # `computer` prelude cannot reach the desktop. Borrow the live Hyprland
      # session's variables from the systemd user manager, which UWSM fills.
      if [[ -z "''${WAYLAND_DISPLAY:-}" ]]; then
        while IFS='=' read -r name value; do
          case "$name" in
            WAYLAND_DISPLAY | DISPLAY | HYPRLAND_INSTANCE_SIGNATURE | XDG_CURRENT_DESKTOP)
              export "$name=$value"
              ;;
          esac
        done < <(${pkgs.systemd}/bin/systemctl --user show-environment 2>/dev/null || true)
        if [[ -n "''${WAYLAND_DISPLAY:-}" ]]; then
          export XDG_SESSION_TYPE=wayland
        fi
      fi
      export PUPPETEER_EXECUTABLE_PATH=${lib.getExe pkgs.chromium}
      # OMP voice follows a Mac attached through herdr (common.ompVoice).
      # libpulse tries the list in order on every new stream, so each
      # recording or TTS reply picks the Mac while its forwarded socket
      # accepts connections and NixOS audio once it refuses. Child processes
      # OMP starts inherit the same routing.
      export PULSE_SERVER="''${PULSE_SERVER:-unix:${common.ompVoice.nixosSocket} unix:''${XDG_RUNTIME_DIR:-/run/user/$(${pkgs.coreutils}/bin/id -u)}/pulse/native}"
    ''}
    exec ${lib.getExe ompPackage} "$@"
  '';
  astra = "openai-codex/gpt-6.3-astra";
  opus = "anthropic/claude-opus-5-6";
  # Save resets for the last half hour unless a quota block would cost at least an hour.
  savedResetPolicy = {
    autoRedeem5h = "yes";
    autoRedeemWeekly = "yes";
    minBlockedMinutes = 60;
    salvageHorizonHours = 0.5;
  };

  # OMP picks a theme slot from the terminal background, so each slot gets a
  # Catppuccin theme on the shared colours: Mocha on the true black in the dark,
  # Latte in the light. Tern has no theme of its own set and wears the same two.
  # Custom themes live in ~/.omp/agent/themes/<name>.json and every colour token
  # is required; `""` means "terminal default", which keeps text in step with
  # whatever the terminal's active theme uses.
  mocha = {
    base = common.stylix.background;
    mantle = "#181825";
    crust = "#11111b";
    surface0 = "#313244";
    surface1 = "#45475a";
    surface2 = "#585b70";
    overlay1 = "#7f849c";
    overlay2 = "#9399b2";
    subtext0 = "#a6adc8";
    red = "#f38ba8";
    mauve = "#cba6f7";
    green = "#a6e3a1";
    yellow = "#f9e2af";
    peach = "#fab387";
    teal = "#94e2d5";
    sapphire = "#74c7ec";
    pink = "#f5c2e7";
    # Green and red at 14% and 12% over black, for the tool result frames.
    successBg = "#172017";
    errorBg = "#1d1114";
  };

  # Text-bearing roles use Latte hues darkened until they clear 4:1 on Latte's
  # base (#eff1f5), the same rule that produces the shared light accent. Pure
  # Latte values stay where they only need to be distinguishable: borders,
  # background tints and comments.
  latte = {
    base = "#eff1f5";
    mantle = "#e6e9ef";
    crust = "#dce0e8";
    surface0 = "#ccd0da";
    surface1 = "#bcc0cc";
    surface2 = "#acb0be";
    overlay1 = "#8c8fa1";
    overlay2 = "#7c7f93";
    subtext0 = "#6c6f85";
    red = "#d20f39";
    mauve = "#8839ef";
    # Darkened for readability on `base`; upstream Latte sits at 2.3-3.0:1.
    green = "#338022";
    yellow = "#9c6314";
    peach = "#be4b08";
    teal = "#147c82";
    sapphire = "#1a7f91";
    pink = "#a4538e";
    # Green and red at 14% and 12% over `base`, for the tool result frames.
    successBg = "#d7e6d9";
    errorBg = "#ecd6de";
  };

  mkOmpTheme =
    {
      name,
      accent,
      palette,
      ghosttyTheme,
    }:
    {
      inherit name;
      colors = {
        inherit accent;
        border = palette.surface1;
        borderAccent = accent;
        borderMuted = palette.surface0;
        success = palette.green;
        error = palette.red;
        warning = palette.yellow;
        muted = palette.subtext0;
        dim = palette.overlay1;
        text = "";
        thinkingText = palette.subtext0;

        selectedBg = palette.surface0;
        userMessageBg = palette.mantle;
        userMessageText = "";
        customMessageBg = palette.crust;
        customMessageText = "";
        customMessageLabel = accent;
        toolPendingBg = palette.mantle;
        toolSuccessBg = palette.successBg;
        toolErrorBg = palette.errorBg;
        toolTitle = "";
        toolOutput = palette.subtext0;

        mdHeading = accent;
        mdLink = accent;
        mdLinkUrl = palette.subtext0;
        mdCode = palette.mauve;
        mdCodeBlock = "";
        mdCodeBlockBorder = palette.surface1;
        mdQuote = palette.subtext0;
        mdQuoteBorder = palette.surface1;
        mdHr = palette.surface1;
        mdListBullet = accent;

        toolDiffAdded = palette.green;
        toolDiffRemoved = palette.red;
        toolDiffContext = palette.subtext0;

        syntaxComment = palette.overlay2;
        syntaxKeyword = palette.mauve;
        syntaxFunction = accent;
        syntaxVariable = "";
        syntaxString = palette.green;
        syntaxNumber = palette.peach;
        syntaxType = palette.yellow;
        syntaxOperator = palette.teal;
        syntaxPunctuation = palette.subtext0;

        thinkingOff = palette.overlay1;
        thinkingMinimal = palette.overlay2;
        thinkingLow = accent;
        thinkingMedium = palette.teal;
        thinkingHigh = palette.mauve;
        thinkingXhigh = palette.red;
        thinkingMax = palette.pink;
        bashMode = palette.teal;
        pythonMode = palette.mauve;

        statusLineBg = palette.mantle;
        statusLineSep = palette.surface2;
        statusLineModel = palette.mauve;
        statusLinePath = accent;
        statusLineGitClean = palette.green;
        statusLineGitDirty = palette.yellow;
        statusLineContext = palette.teal;
        statusLineSpend = palette.sapphire;
        statusLineStaged = palette.green;
        statusLineDirty = palette.peach;
        statusLineUntracked = palette.red;
        statusLineOutput = "";
        statusLineCost = palette.peach;
        statusLineSubagents = palette.mauve;
      };
      export = {
        pageBg = palette.base;
        cardBg = palette.mantle;
        infoBg = palette.crust;
      };
      # Read by Tern: the terminal it draws gets Ghostty's palette, where it
      # would otherwise make up 16 colours from the ones above. Tern still
      # adjusts a colour that has under 3:1 contrast, as several Latte ones do.
      terminal = {
        inherit (common.stylix.terminalColors lib config.programs.ghostty.themes.${ghosttyTheme})
          background
          foreground
          cursor
          ansi
          ;
      };
    };

  # Built-in theme names win over custom files of the same name, hence the
  # `-stylix` suffix.
  ompDarkTheme = mkOmpTheme {
    name = "catppuccin-mocha-stylix";
    accent = common.stylix.accent;
    palette = mocha;
    ghosttyTheme = "stylix";
  };
  ompLightTheme = mkOmpTheme {
    name = "catppuccin-latte-stylix";
    accent = common.stylix.accentLight;
    palette = latte;
    ghosttyTheme = "stylix-light";
  };
in
{
  config = lib.mkIf (config.home.username == "tom") {
    sops = {
      defaultSopsFile = ../../../secrets/omp-hindsight.yaml;
      age.keyFile = "${config.home.homeDirectory}/.config/sops/age/keys.txt";
      secrets.hindsight-api-token = {
        key = "hindsight-api-token";
        mode = "0400";
      };
    };

    # Keep the bearer token out of the Nix store and config.yml. The wrapper
    # reads the sops-nix runtime secret immediately before starting OMP.
    programs.omp.package = ompWithHindsight;

    # OMP starts a language server it finds on PATH for the files it knows, and
    # so gives agents definitions, references and errors after an edit. The one
    # for TypeScript comes from ../packages. Sessions in one project share them.
    home.packages = [
      pkgs.nixd
      pkgs.basedpyright
      pkgs.bash-language-server
      # What bash-language-server reports errors with.
      pkgs.shellcheck
    ];

    # Copied to ~/.omp/agent/config.yml as a writable file on every switch:
    # OMP's own /settings edits persist until the next rebuild overwrites
    # them, so change settings here rather than in the TUI.
    programs.omp.settings = {
      codexResets = savedResetPolicy;
      claudeResets = savedResetPolicy // {
        autoRedeemFable = "yes";
      };
      # Off: OMP runs inside Herdr panes, and since OMP 18.1.12 this toast is
      # routed through `herdr notification show`, which duplicates Herdr's own
      # agent-state "omp finished" toast (the one the Quickshell bar reconciles
      # and dismisses per pane). Ask/error notifications are not gated by this.
      completion.notify = "off";
      # OMP's default sleep prevention takes a logind `idle` block lock while
      # an agent works. On Linux, logind's IdleAction is `ignore`, so the lock
      # prevents no suspend; hypridle reads it as user activity and skips the
      # OLED dim, clock saver and DPMS-off stages for the whole agent run.
      # macOS keeps the default, where the lock is a real `caffeinate -i`.
      power = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
        sleepPrevention = "off";
      };
      # Agents default to a hidden browser (ABKit from ../tern, or Chromium
      # where ABKit falls short) so nothing opens on screen. Relay into Helium
      # (`app.relay: true`) is reserved for tasks that need the user's logged-in
      # session; see agent/RULES.md.
      browser = {
        headless = true;
        # Otherwise OMP in a Tern pane opens its pages over that pane, whatever
        # `headless` says. `app: "tern"` still does, when asked for.
        tern = false;
      };
      # Opt-in tools. `generate_image` runs on the `image` model role;
      # `computer` is the host-desktop Eval prelude (screenshots, input,
      # AT-SPI); `github` wraps the `gh` CLI, which must be on PATH.
      generate_image.enabled = true;
      computer.enabled = true;
      github.enabled = true;
      # Dictation: the microphone beside Send in Tern, or holding Space.
      stt.enabled = true;

      modelRoles = {
        default = "${opus}:xhigh";
        slow = "${astra}:xhigh";
        plan = "${astra}:xhigh";
        task = "${astra}:xhigh";
        advisor = "${astra}:xhigh";
        vision = "${astra}:xhigh";
        # Keep routine helpers and fast workers one effort level below @task.
        smol = "${astra}:high";
        commit = "${astra}:high";
        tiny = "${astra}:high";
        memory = "${astra}:high";
        judge = astra;
        # The automatic hosted-search selector substitutes Luna for Astra.
        web = astra;
        image = "openai-codex/gpt-image-2";
      };
      # Provider quota is finite and unpredictable per plan. Model-keyed fallback
      # chains (keys containing "/") follow the model wherever it is active,
      # including inside vibe/task subagents, so a 429 or a depleted usage
      # reserve on one provider moves the turn to the next model and reverts
      # when the cooldown ends.
      retry = {
        usageAwareFallback = true;
        usageReservePct = 10;
        usageReservePolicy = "auto";
        fallbackChains = {
          "${astra}" = [ "${opus}:xhigh" ];
          "${opus}" = [ "${astra}:xhigh" ];
          "anthropic/claude-fable-5-2" = [
            "${opus}:xhigh"
            "${astra}:xhigh"
          ];
        };
      };
      advisor.enabled = true;

      symbolPreset = "nerd";
      # Editor + status line layout; default `box` draws a rounded frame
      # around the input. Other values: claude, pi.
      composer.shape = "borderless";

      # Shared remote memory for Linux and macOS. Tagged scoping isolates
      # unrelated repositories by default; this repo's .omp/config.yml selects
      # a dedicated bank because its checkout basename differs between hosts.
      memory.backend = "hindsight";
      hindsight = {
        apiUrl = "https://hindsight.home.tomkoreny.com";
        scoping = "per-project-tagged";
        # Terka's omp writes to the same bank. omp labels the speaker only as
        # "user", so this context (sent with every retain into Hindsight's
        # extraction prompt) is what makes facts read "Tom prefers ..."
        # instead of a "user" that could be either of them. Hers names Terka.
        retainContext = "omp coding-agent session with Tom Koreny. Tom writes the user turns: attribute preferences, priorities, and personal facts from them to Tom by name, not to a generic user.";
      };
      # The eval tool otherwise looks for `python`/`python3` on PATH, which
      # nothing on these hosts provides, so `language: "py"` cells failed with
      # "Python backend is unavailable". The bundled runner needs 3.10+ and no
      # extra packages.
      python.interpreter = lib.getExe pkgs.python3;
      theme = {
        dark = ompDarkTheme.name;
        light = ompLightTheme.name;
      };
      # OMP re-runs the setup wizard (theme picker included) whenever this is
      # older than the onboarding version the running build writes; every
      # rebuild reverts the file to this value, so if the wizard reappears
      # after an OMP upgrade, bump it to what the new build wrote to
      # ~/.omp/agent/config.yml.
      setupVersion = 3;
    };

    # Files are listed one by one rather than as directory symlinks: an
    # existing imperative directory is not covered by
    # home-manager.backupFileExtension, while an individual file is, so the
    # first switch renames the current copies to *.hm-bak instead of failing.
    home.file = {

      ".omp/agent/AGENTS.md".source = ./agent/AGENTS.md;
      ".omp/agent/RULES.md".source = ./agent/RULES.md;
      ".omp/agent/models.yml".source = ./agent/models.yml;
      # Advisor-only guidance: appended to the reviewer's prompt, never to the
      # primary agent's.
      ".omp/agent/WATCHDOG.md".source = ./agent/WATCHDOG.md;
      # Replaces OMP's built-in `default` personality block, which asks for
      # fragments and arrow shorthand; this one asks for whole plain sentences.
      ".omp/agent/PERSONALITY.md".source = ./agent/PERSONALITY.md;

      ".omp/agent/rules/slop-guard.md".source = ./agent/rules/slop-guard.md;
      ".omp/agent/rules/no-stub-delivery.md".source = ./agent/rules/no-stub-delivery.md;
      # Git policy: commit freely as Tom alone, resolve a remote before pushing
      # to it, and never rewrite history unasked.
      ".omp/agent/rules/no-agent-attribution.md".source = ./agent/rules/no-agent-attribution.md;
      ".omp/agent/rules/push-needs-permission.md".source = ./agent/rules/push-needs-permission.md;
      ".omp/agent/rules/no-history-rewrite.md".source = ./agent/rules/no-history-rewrite.md;

      ".omp/agent/skills/diagnose/SKILL.md".source = ./agent/skills/diagnose/SKILL.md;
      ".omp/agent/skills/verify-claim/SKILL.md".source = ./agent/skills/verify-claim/SKILL.md;
      ".omp/agent/skills/grill/SKILL.md".source = ./agent/skills/grill/SKILL.md;
      # Hidden from the model; `/skill:bro` restates the last reply plainly.
      ".omp/agent/skills/bro/SKILL.md".source = ./agent/skills/bro/SKILL.md;
      # Anthropic's frontend-design skill, vendored with its upstream license.
      ".omp/agent/skills/frontend-design/SKILL.md".source = ./agent/skills/frontend-design/SKILL.md;
      ".omp/agent/skills/frontend-design/LICENSE.txt".source = ./agent/skills/frontend-design/LICENSE.txt;

      ".omp/agent/themes/${ompDarkTheme.name}.json".text = builtins.toJSON ompDarkTheme;
      ".omp/agent/themes/${ompLightTheme.name}.json".text = builtins.toJSON ompLightTheme;

      # OMP shadows both of these with its own native files above; they carry
      # the same rules for sessions run through Claude Code and Codex directly.
      ".claude/CLAUDE.md".source = ./claude/CLAUDE.md;
      ".codex/AGENTS.md".source = ./codex/AGENTS.md;
    };
  };
}
