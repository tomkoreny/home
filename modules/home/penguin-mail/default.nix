# Penguin Mail (github.com/c9dev/penguin-mail): a GTK mail, calendar and
# contacts client that speaks Microsoft Graph, on trial beside Betterbird
# (modules/home/betterbird), which stays the configured client. Mail links keep
# opening Evolution on NixOS (modules/home/evolution).
#
# Accounts are added in the app. Their passwords and tokens go to the Secret
# Service keyring on Linux and to the Keychain on macOS. Its MCP server is off
# by default and should stay off: it sends mail for any client without asking.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.tomkoreny.penguin-mail;
  common = import ../../../lib/common { };
  isDarwin = pkgs.stdenv.hostPlatform.isDarwin;
  version = "1.1.3";

  # Upstream's flake has no macOS output, so both platforms take the source
  # and the release directly.
  linuxPenguinMail =
    (pkgs.callPackage "${inputs.penguin-mail-src}/packaging/nix/package.nix" { }).overrideAttrs
      (old: {
        # Themes do not reach the booking and sign-in code cards inside
        # messages. Their dark palette is hard-coded, so point it at the
        # page's own colours, which do follow the theme.
        postPatch = (old.postPatch or "") + ''
          substituteInPlace client/src/render/cards.rs \
            --replace-fail '"#242428", "#1e1e21", "#2c2c31", "#39393f", "#f4f4f6", "#a6a6af", "#6e6e77", "#3a3a40",' \
                           '"color-mix(in srgb,var(--fg) 22%,var(--bg))", "var(--bg)", "color-mix(in srgb,var(--fg) 14%,transparent)", "color-mix(in srgb,var(--fg) 20%,transparent)", "var(--fg)", "color-mix(in srgb,var(--fg) 75%,transparent)", "color-mix(in srgb,var(--fg) 55%,transparent)", "color-mix(in srgb,var(--fg) 34%,var(--bg))",' \
            --replace-fail '"#ff7a1a", "#ff7a1a", "#1e1e21", "#57e389", "#f8c65c", "#ff8a8d", "18%",' \
                           '"var(--accent-text)", "var(--accent)", "var(--bg)", "#a6e3a1", "#f9e2af", "#f38ba8", "18%",'
        '';
      });

  # Not notarized, only ad hoc signed. Gatekeeper checks downloads that carry
  # the quarantine attribute, which a Nix fetch does not set.
  darwinPenguinMail = pkgs.stdenvNoCC.mkDerivation {
    pname = "penguin-mail";
    inherit version;
    src = pkgs.fetchurl {
      url = "https://github.com/c9dev/penguin-mail/releases/download/v${version}/penguin-mail-${version}-macos-arm64-unsigned.zip";
      hash = "sha256-3r5uEvoSYhfY1f5jgz0dcoXKJQubLqj8SF6NBbVXmhE=";
    };
    nativeBuildInputs = [ pkgs.unzip ];
    sourceRoot = ".";
    # Changing a file in the bundle breaks its signature, and Apple silicon
    # refuses to run it then.
    dontFixup = true;
    installPhase = ''
      runHook preInstall

      mkdir -p "$out/Applications"
      mv "Penguin Mail.app" "$out/Applications/Penguin Mail.app"

      runHook postInstall
    '';
    meta = {
      description = "Mail, calendar and contacts client";
      homepage = "https://penguin-mail.com";
      license = lib.licenses.gpl3Plus;
      platforms = [ "aarch64-darwin" ];
      sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    };
  };

  theme = (pkgs.formats.toml { }).generate "catppuccin-mocha-stylix.toml" {
    name = "Catppuccin Mocha (Stylix)";
    style = "dark";
    colors = {
      window_bg = common.stylix.background;
      sidebar_bg = "#313244";
      view_bg = common.stylix.background;
      card_bg = "#313244";
      window_fg = "#cdd6f4";
      dim_fg = "#a6adc8";
      accent_color = common.stylix.accent;
    };
  };

  # On macOS the app looks for themes where GLib keeps configuration and for
  # its settings where Apple does.
  settingsFile =
    if isDarwin then
      "${config.home.homeDirectory}/Library/Application Support/penguin-mail/settings.toml"
    else
      "${config.xdg.configHome}/penguin-mail/settings.toml";
  ownedSettings = {
    # Stylix gives GTK apps its dark colours on both platforms, whatever the
    # system appearance. In light mode they would meet the app's light surfaces
    # and leave the message list unreadable.
    color_scheme = "dark";
    themes = {
      # A theme's id is its file name.
      dark = "catppuccin-mocha-stylix";
      # Also keeps the holiday accents off; the holiday pictures stay.
      accent = true;
    };
  };
  settingsPython = pkgs.python3.withPackages (pythonPackages: [ pythonPackages.tomlkit ]);
in
{
  options.tomkoreny.penguin-mail.enable = lib.mkEnableOption "the Penguin Mail client";

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = lib.elem pkgs.stdenv.hostPlatform.system [
          "x86_64-linux"
          "aarch64-darwin"
        ];
        message = "The Penguin Mail module supports x86_64 Linux and Apple silicon macOS.";
      }
    ];

    home.packages = [ (if isDarwin then darwinPenguinMail else linuxPenguinMail) ];

    xdg.configFile."penguin-mail/themes/catppuccin-mocha-stylix.toml".source = theme;

    # The app rewrites the rest of its settings itself, so own only the theme.
    home.activation.penguinMailTheme = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      run ${settingsPython}/bin/python3 ${./merge-settings.py} \
        ${lib.escapeShellArg settingsFile} ${lib.escapeShellArg (builtins.toJSON ownedSettings)}
    '';
  };
}
