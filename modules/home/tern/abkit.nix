# ABKit (github.com/stencil-hq/abkit): Stencil's WebKit build. Tern draws its
# browser blocks with it, and omp's hidden browser runs its `ABHost`.
{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
}:
let
  # The download server files a release under the id of its build, so the pin is
  # that id and the version together; bump-pins.py moves both at once.
  release = "20261210-053324-adbbe09/abkit-0.2.10";
  version = lib.last (lib.splitString "/abkit-" release);

  sources = {
    x86_64-linux = fetchurl {
      url = "https://dl.stencil.so/builds/abkit/${release}-linux-x64.tar.gz";
      hash = "sha256-HlfcQtgr4RyLqkoAzpfd2gbNy34+QvbGDaz7YC0sAwI=";
    };

    aarch64-darwin = fetchurl {
      url = "https://dl.stencil.so/builds/abkit/${release}-darwin-arm64.tar.gz";
      hash = "sha256-ek6RVjlcf6azjLmJcQlzd7mPKj/4FDvQ8xs4NujxDtY=";
    };
  };
in
stdenv.mkDerivation {
  pname = "abkit";
  inherit version;

  src =
    sources.${stdenv.hostPlatform.system}
      or (throw "Unsupported ABKit system: ${stdenv.hostPlatform.system}");

  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;
  # On macOS the engine is signed and finds its libraries relative to itself. On
  # Linux it brings every library except glibc, libstdc++ and libgcc_s.
  dontFixup = stdenv.hostPlatform.isDarwin;
  nativeBuildInputs = lib.optional stdenv.hostPlatform.isLinux autoPatchelfHook;
  buildInputs = lib.optional stdenv.hostPlatform.isLinux stdenv.cc.cc.lib;

  # omp replaces an engine older than the newest release with its own download,
  # which cannot start on NixOS, unless a manager.json two folders above the
  # engine says that something else updates it.
  installPhase = ''
    runHook preInstall

    mkdir -p "$out/versions"
    cp -R . "$out/versions/${version}"
    echo ${version} > "$out/versions/${version}/VERSION"
    echo '{"manager":"nix","name":"Nix"}' > "$out/manager.json"

    runHook postInstall
  '';

  # The check upstream's installer makes: the host answers a greeting.
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck

    printf '\014\000\000\000{"hello":{}}' \
      | HOME="$TMPDIR" "$out/versions/${version}/ABHost" > "$TMPDIR/hello" 2>&1 || true
    grep -q '"welcome"' "$TMPDIR/hello" || { cat "$TMPDIR/hello"; exit 1; }

    runHook postInstallCheck
  '';

  meta = {
    description = "WebKit engine for Tern's browser blocks and omp's hidden browser";
    homepage = "https://github.com/stencil-hq/abkit";
    license = with lib.licenses; [
      bsd2
      lgpl2Plus
    ];
    platforms = builtins.attrNames sources;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
