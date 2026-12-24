# Tesseract (github.com/surakin/tesseract): a native Matrix client on the Matrix
# Rust SDK, on trial beside Komai (modules/home/komai) and Element
# (modules/home/element). It has nothing to do with the Tesseract OCR engine,
# which owns the command name `tesseract`; on Linux this one is
# `tesseract-matrix`.
#
# Accounts are added in the app. It signs in with OIDC and a redirect to
# 127.0.0.1 on Linux and to the io.github.surakin scheme on macOS. The
# homeserver registers a client only when its redirect is listed in
# TUWUNEL_OIDC_REGISTRATION_ALLOWED_REDIRECT_HOSTS (homelab-services).
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.tomkoreny.tesseract;
  version = "0.9.11";
  meta = {
    description = "Native Matrix desktop client";
    homepage = "https://surakin.github.io/tesseract/";
    license = lib.licenses.gpl3Plus;
    mainProgram = "tesseract-matrix";
  };

  # Upstream's .deb and AppImage are built without libsecret and keep the login
  # token in a plain file. A source build stores it in the keyring.
  linuxTesseract = pkgs.callPackage ./package.nix {
    src = inputs.tesseract-src;
    inherit version meta;
  };

  darwinTesseract = pkgs.stdenvNoCC.mkDerivation {
    pname = "tesseract-matrix";
    inherit version;
    src = pkgs.fetchurl {
      url = "https://github.com/surakin/tesseract/releases/download/v${version}/Tesseract-${version}-arm64.dmg";
      hash = "sha256-APL9OKkaz7DdEl6NCN3LPSVMVez3RPVtD25ANk5BDx0=";
    };
    nativeBuildInputs = [ pkgs.undmg ];
    sourceRoot = ".";
    # The bundle is signed and notarized; changing a file in it breaks that.
    dontFixup = true;
    installPhase = ''
      runHook preInstall

      mkdir -p "$out/Applications"
      mv Tesseract.app "$out/Applications/Tesseract.app"

      runHook postInstall
    '';
    meta = removeAttrs meta [ "mainProgram" ] // {
      platforms = [ "aarch64-darwin" ];
      sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    };
  };
in
{
  options.tomkoreny.tesseract.enable = lib.mkEnableOption "the Tesseract Matrix client";

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = lib.elem pkgs.stdenv.hostPlatform.system [
          "x86_64-linux"
          "aarch64-darwin"
        ];
        message = "The Tesseract module supports x86_64 Linux and Apple silicon macOS.";
      }
    ];

    home.packages = [
      (if pkgs.stdenv.hostPlatform.isDarwin then darwinTesseract else linuxTesseract)
    ];
  };
}
