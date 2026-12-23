{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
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
stdenv.mkDerivation (finalAttrs: {
  pname = "tern";
  version = "1.0.3";

  # Upstream's release build. Building from source needs a pinned nightly Rust
  # (upstream's flake is an open pull request, stencil-hq/tern#74).
  src = fetchurl {
    url = "https://github.com/stencil-hq/tern/releases/download/v${finalAttrs.version}/Tern-${finalAttrs.version}-linux-x86_64.tar.gz";
    hash = "sha256-dzBIZretuffQHTKmGrN5k0pw3ziRYZDDbu/PblOnBJ0=";
  };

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

  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall

    install -Dm755 tern "$out/bin/tern"
    install -Dm644 LICENSE THIRD-PARTY-NOTICES.txt -t "$out/share/licenses/tern"

    runHook postInstall
  '';

  # The archive has no desktop entries or icons: Tern writes them itself, naming
  # the binary that runs. That needs the patched binary, so it happens here,
  # after autoPatchelf.
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck

    export HOME="$TMPDIR"
    "$out/bin/tern" --version | grep -F "tern ${finalAttrs.version} "
    XDG_DATA_HOME="$out/share" XDG_DATA_DIRS="" XDG_CONFIG_HOME="$TMPDIR/config" "$out/bin/tern" register
    # The "Open with" entry claims JSON, YAML, images and more, and would become
    # the default for every type no other app here is set for.
    rm "$out/share/applications/so.stencil.tern.open.desktop"
    test -f "$out/share/applications/so.stencil.tern.desktop"

    runHook postInstallCheck
  '';

  meta = {
    description = "Terminal whose sessions outlive the window and that draws OMP natively";
    homepage = "https://stencil.so/tern";
    license = lib.licenses.mit;
    mainProgram = "tern";
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
})
