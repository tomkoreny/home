{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
  makeFontsConf,
  dejavu_fonts,
  herdr-app,
}:
stdenvNoCC.mkDerivation {
  pname = "herdr-chat";
  version = "0-unstable-2026-12-11";

  # Tom's fork of azaeldrm/herdr-chat, a young single-author project: upstream
  # plus OMP (its chat, its slash commands with their choices, a status line
  # with the model and thinking level, a card with its to-do list and running
  # subagents, what it is doing right now and the background jobs it waits on,
  # its ask form shown whole and
  # answered from the card, and its approvals, confirmations and pickers as
  # cards too, from the OMP extension in omp/ and OMP's screen), and pictures
  # in agents' replies and the ones their tools looked at, copied from the
  # agent's machine. The fork's `omp` branch uses Herdr 0.1.21's mod API.
  # A Herdr mod is unsandboxed code with the user's access; upstream was read
  # before forking (it runs python3, hc, sh, env and rm). The fork also runs
  # `omp --mode rpc --no-session`. Dictation uses the GUI computer's mic on
  # request and follows OMP's speech model choice, which can be a cloud provider.
  # Upstream's repository is gone (404 since November 2026), so the fork is
  # the only source. bump-pins.py does not move it: read the diff, then change
  # rev and hash.
  src = fetchFromGitHub {
    owner = "tomkoreny";
    repo = "herdr-chat";
    rev = "50e51a4aa56899d873939c0fa4d92864390d7a01";
    hash = "sha256-1tC5/1sMAcbCqm9+3S/8NSJRJ7G6OUDFjinnux1fEFc=";
  };

  dontConfigure = true;
  dontBuild = true;
  # The files are copied into the app's home as they are; no store paths in them.
  dontFixup = true;

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/mods" "$out/layouts" "$out/omp"
    cp -r mods/herdr-chat "$out/mods/herdr-chat"
    cp layouts/herdr-chat.json "$out/layouts/herdr-chat.json"
    cp omp/herdr-chat-live.ts "$out/omp/herdr-chat-live.ts"

    runHook postInstall
  '';

  # The app loads the mod once, without a window. A Herdr release that drops
  # something the mod imports fails here instead of in the chat view. On Linux
  # only, which is where CI builds it before a pin is pushed: on macOS
  # `herdr-app check` hands the check to a launchd job in the user's GUI
  # session, a Nix build user has no such session, and the fallback, checking
  # in the build's own process, hung in one of two builds on a hosted macOS
  # runner (0.1.20, December 2026: one passed in two seconds, the other
  # printed nothing for 78 minutes, until the job was cancelled). A check that
  # may never return has no place in a build nobody watches. In CI the macOS
  # check runs outside the build instead, as the runner's own account:
  # .github/scripts/check-chat-mod.sh. On Linux the app needs a font
  # to start, and the sandbox has none. It writes its type files beside a mod
  # it loads, so it gets a copy.
  doInstallCheck = stdenvNoCC.hostPlatform.isLinux;
  nativeInstallCheckInputs = [ herdr-app ];
  installCheckPhase = ''
    runHook preInstallCheck

    cp -r "$out/mods/herdr-chat" "$TMPDIR/herdr-chat"
    HOME="$TMPDIR" FONTCONFIG_FILE=${makeFontsConf { fontDirectories = [ dejavu_fonts ]; }} \
      herdr-app check "$TMPDIR/herdr-chat"

    runHook postInstallCheck
  '';

  meta = {
    description = "Herdr layout and mod that show a coding agent's terminal as a chat, with OMP support";
    homepage = "https://github.com/tomkoreny/herdr-chat";
    license = lib.licenses.mit;
    inherit (herdr-app.meta) platforms;
  };
}
