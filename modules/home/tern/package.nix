{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  unzip,
  libglvnd,
  libpulseaudio,
  libx11,
  libxcb,
  libxkbcommon,
  linux-pam,
  pipewire,
  vulkan-loader,
  wayland,
  webkitgtk_4_1,
}:
let
  version = "1.0.3";

  # Upstream's release builds. Building from source needs a pinned nightly Rust
  # (upstream's flake is an open pull request, stencil-hq/tern#74).
  sources = {
    x86_64-linux = fetchurl {
      url = "https://github.com/stencil-hq/tern/releases/download/v${version}/Tern-${version}-linux-x86_64.tar.gz";
      hash = "sha256-dzBIZretuffQHTKmGrN5k0pw3ziRYZDDbu/PblOnBJ0=";
    };

    aarch64-darwin = fetchurl {
      url = "https://github.com/stencil-hq/tern/releases/download/v${version}/Tern-${version}-macos-arm64.zip";
      hash = "sha256-e+s0STUxgl/w3JrCJEa/gRKz8Q5Kyzyz/gmyM9mJvks=";
    };
  };
in
stdenv.mkDerivation (
  {
    pname = "tern";
    inherit version;

    src =
      sources.${stdenv.hostPlatform.system}
        or (throw "Unsupported Tern system: ${stdenv.hostPlatform.system}");

    dontConfigure = true;
    dontBuild = true;
    doInstallCheck = true;

    meta = {
      description = "Terminal whose sessions outlive the window and that draws OMP natively";
      homepage = "https://stencil.so/tern";
      license = lib.licenses.mit;
      mainProgram = "tern";
      platforms = builtins.attrNames sources;
      sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    };
  }
  // lib.optionalAttrs stdenv.hostPlatform.isLinux {
    nativeBuildInputs = [ autoPatchelfHook ];
    buildInputs = [ stdenv.cc.cc.lib ];

    # Opened at run time instead of linked, so autoPatchelf cannot find them.
    # They go into the binary's run path rather than a wrapper's environment,
    # which every shell and agent Tern starts would inherit.
    runtimeDependencies = [
      libglvnd
      libpulseaudio
      libx11
      libxcb
      libxkbcommon
      linux-pam
      pipewire
      vulkan-loader
      wayland
      webkitgtk_4_1
    ];

    installPhase = ''
      runHook preInstall

      install -Dm755 tern "$out/bin/tern"
      install -Dm644 LICENSE THIRD-PARTY-NOTICES.txt -t "$out/share/licenses/tern"

      runHook postInstall
    '';

    # The archive has no desktop entries or icons: Tern writes them itself, naming
    # the binary that runs. That needs the patched binary, so it happens here,
    # after autoPatchelf.
    installCheckPhase = ''
      runHook preInstallCheck

      export HOME="$TMPDIR"
      "$out/bin/tern" --version | grep -F "tern ${version} "
      XDG_DATA_HOME="$out/share" XDG_DATA_DIRS="" XDG_CONFIG_HOME="$TMPDIR/config" "$out/bin/tern" register
      # The "Open with" entry claims JSON, YAML, images and more, and would become
      # the default for every type no other app here is set for.
      rm "$out/share/applications/so.stencil.tern.open.desktop"
      test -f "$out/share/applications/so.stencil.tern.desktop"

      runHook postInstallCheck
    '';
  }
  // lib.optionalAttrs stdenv.hostPlatform.isDarwin {
    nativeBuildInputs = [ unzip ];
    sourceRoot = ".";

    # The signed bundle as it is, and its executable under the name the Linux
    # build has. Upstream links the command the same way.
    installPhase = ''
      runHook preInstall

      mkdir -p "$out/Applications" "$out/bin"
      cp -R Tern.app "$out/Applications/Tern.app"
      ln -s ../Applications/Tern.app/Contents/MacOS/tern "$out/bin/tern"

      runHook postInstall
    '';

    # Stripping or patching a file would break the bundle's signature, which the
    # permissions macOS grants to Tern hang on.
    dontFixup = true;

    installCheckPhase = ''
      runHook preInstallCheck

      HOME="$TMPDIR" "$out/bin/tern" --version | grep -F "tern ${version} "

      runHook postInstallCheck
    '';
  }
)
