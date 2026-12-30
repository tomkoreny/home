{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
# The macOS bar, with the look of the Quickshell one: frosted capsules, and an
# island that grows out of the notch. mac-bar.m is the program; it shows the two
# pages in page/ and passes them what feed.py gathers from the shared bar
# backends. The native menu bar is set to auto-hide so the two do not overlap;
# it still slides in over the bar when the pointer touches the top edge, so app
# menus and Control Center stay reachable.
let
  cfg = config.tomkoreny.mac-bar;
  backends = config.tomkoreny.bar-backends;
  common = import ../../../lib/common { };
  fontFamily = (common.stylix.fonts pkgs inputs).sansSerif.name;
  providerLogos = import ../bar-backends/provider-logos.nix pkgs;

  # The Linux bar's outline icons, by the name of their file.
  outlineIcons = ../quickshell-bar/icons;
  # Which program each belongs to here. One without an entry shows its own icon.
  appIcons = {
    "com.apple.finder" = "files";
    "com.hnc.Discord" = "discord";
    "com.jetbrains.WebStorm" = "webstorm";
    "com.jetbrains.datagrip" = "datagrip";
    "com.microsoft.teams2" = "teams";
    "com.mitchellh.ghostty" = "ghostty";
    "com.tinyspeck.slackmacgap" = "slack";
    "com.valvesoftware.steam" = "steam";
    "dev.zed.Zed" = "zed";
    "im.gnomos.tesseract" = "tesseract";
    "im.riot.app" = "element";
    "io.github.c9dev.PenguinMail" = "penguin-mail";
    "net.imput.helium" = "helium";
    "org.kicad.kicad" = "kicad";
    "so.stencil.tern" = "tern";
  };
  outline =
    name:
    builtins.replaceStrings [ "#fff" ] [ "currentColor" ] (
      builtins.readFile "${outlineIcons}/${name}.svg"
    );
  # Pages opened from a file may not load others, so the icons are a script.
  icons = pkgs.runCommand "mac-bar-icons.js" { nativeBuildInputs = [ pkgs.jq ]; } ''
    {
      printf 'const APP_ICONS = %s;\nconst ICONS = ' ${lib.escapeShellArg (builtins.toJSON appIcons)}
      jq -c \
        --rawfile anthropic ${providerLogos.anthropic} \
        --rawfile openai ${providerLogos.openai} \
        '. + {$anthropic, $openai}' \
        ${pkgs.writeText "outline-icons.json" (
          builtins.toJSON (lib.genAttrs (lib.unique (lib.attrValues appIcons)) outline)
        )}
      echo ';'
    } > "$out"
  '';

  # The Linux wallpaper's shaders in the dialect of WebGL 2.
  sky = ../sky-wallpaper;
  shaders = pkgs.runCommand "mac-bar-shaders.js" { nativeBuildInputs = [ pkgs.jq ]; } ''
    convert() {
      sed -E \
        -e 's/^#version 440$/#version 300 es\nprecision highp float;/' \
        -e 's/^layout\(std140, binding = 0\)/layout(std140)/' \
        -e 's/^layout\(binding = [0-9]+\) uniform/uniform/' \
        -e "s/^layout\(location = [0-9]+\) $2 /$2 /" "$1"
    }
    convert ${sky}/landscape.frag in > landscape
    convert ${sky}/weather.vert out > vertex
    convert ${sky}/weather.frag in > fragment
    {
      printf 'const SHADERS = '
      jq -nc --rawfile landscape landscape --rawfile weatherVertex vertex --rawfile weatherFragment fragment \
        '{$landscape, $weatherVertex, $weatherFragment}'
      echo ';'
    } > "$out"
  '';

  look = pkgs.replaceVars ./page/look.css {
    inherit (common.stylix) accent accentLight;
    inherit fontFamily;
  };
  pages = pkgs.runCommand "mac-bar-pages" { } ''
    mkdir -p "$out"
    cp ${./page}/*.html ${./page}/*.js "$out/"
    cp ${look} "$out/look.css"
    cp ${icons} "$out/icons.js"
    cp ${shaders} "$out/shaders.js"
    # Copied, as a page may read only what lies in its own directory.
    mkdir "$out/scenes"
    cp ${sky}/scenes/centre-*.jpg "$out/scenes/"
  '';

  # Objective-C, as clang and the SDK are in every Mac's store already; the
  # Swift toolchain would be another 4 GB there.
  macBar = pkgs.runCommandCC "mac-bar" { meta.mainProgram = "mac-bar"; } ''
    mkdir -p "$out/bin"
    $CC -fobjc-arc -O2 -Wall \
      -framework Cocoa -framework WebKit -framework IOKit -framework QuartzCore \
      ${./mac-bar.m} -o "$out/bin/mac-bar"
  '';

  feedScript = pkgs.replaceVars ./feed.py {
    aerospace = lib.optionalString config.tomkoreny.aerospace.enable (lib.getExe pkgs.aerospace);
    upgradeStatus = common.darwinAutoUpgrade.statusFile;
    upgradeLog = common.darwinAutoUpgrade.log;
    backupStatus = lib.optionalString cfg.backupWarning common.darwinBackup.statusFile;
    backupLog = common.darwinBackup.log;
  };
  feed =
    pkgs.runCommand "mac-bar-feed"
      {
        nativeBuildInputs = [ pkgs.makeWrapper ];
        meta.mainProgram = "mac-bar-feed";
      }
      ''
        mkdir -p "$out/lib" "$out/bin"
        # Python looks for panels.py beside the script.
        cp -r ${backends.helpers.panels}/lib/bar-panels "$out/lib/mac-bar-feed"
        chmod u+w "$out/lib/mac-bar-feed"
        cp ${feedScript} "$out/lib/mac-bar-feed/feed.py"
        makeWrapper ${pkgs.python3}/bin/python3 "$out/bin/mac-bar-feed" \
          --add-flags "$out/lib/mac-bar-feed/feed.py"
      '';

  # The feed starts herdr-view (Ghostty from Homebrew) and `open`; launchd
  # agents do not inherit the login shell PATH.
  agentPath = lib.concatStringsSep ":" [
    "${config.home.profileDirectory}/bin"
    "/run/current-system/sw/bin"
    "/opt/homebrew/bin"
    "/usr/bin"
    "/bin"
    "/usr/sbin"
    "/sbin"
  ];
in
{
  options.tomkoreny.mac-bar = {
    enable = lib.mkEnableOption "the bar on macOS";
    # A home profile cannot see the system's options when it is evaluated on
    # its own, so the host that enables modules/darwin/backup says so here.
    backupWarning = lib.mkEnableOption "the warning about this Mac's backup (modules/darwin/backup)";
    pages = lib.mkOption {
      type = lib.types.package;
      default = pages;
      readOnly = true;
      description = "The bar's pages, which any browser can show for a look at a change.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = pkgs.stdenv.hostPlatform.isDarwin;
        message = "tomkoreny.mac-bar is macOS-only.";
      }
    ];

    tomkoreny.bar-backends.enable = true;

    home.packages = [
      feed
      macBar
    ];

    launchd.agents.mac-bar = {
      enable = true;
      config = {
        ProgramArguments = [
          (lib.getExe macBar)
          "serve"
          "${pages}"
          (lib.getExe feed)
        ];
        EnvironmentVariables.PATH = agentPath;
        KeepAlive = true;
        RunAtLoad = true;
        ProcessType = "Interactive";
        StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/mac-bar.log";
      };
    };

    targets.darwin.defaults.NSGlobalDomain = {
      _HIHideMenuBar = true;
      # System Settings > Menu Bar > "Show menu bar background". Without it the
      # revealed menu bar is transparent and its text draws over the bar.
      SLSMenuBarUseBlurredAppearance = true;
    };
    # macOS reads both defaults only at login or when System Settings applies
    # them, so without this the native bar keeps drawing over ours until the
    # next login. The notification re-reads the hiding setting, and SkyLight's
    # SLSSetMenuBarUseBlurredAppearance applies the background.
    home.activation.applyMenuBarHiding = lib.hm.dag.entryAfter [ "setDarwinDefaults" ] ''
      run /usr/bin/osascript -l JavaScript -e 'ObjC.import("Foundation"); $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately("AppleInterfaceMenuBarHidingChangedNotification", $(), $(), true)'
      run /usr/bin/osascript -l JavaScript -e 'ObjC.bindFunction("dlopen", ["void*", ["char*", "int"]]); $.dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", 1); ObjC.bindFunction("SLSSetMenuBarUseBlurredAppearance", ["int", ["bool"]]); $.SLSSetMenuBarUseBlurredAppearance(true)' >/dev/null
    '';
  };
}
