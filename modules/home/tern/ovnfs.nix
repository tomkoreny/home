# ovnfs (github.com/stencil-hq/ovnfs): copy-on-write checkouts of a folder for
# agents. On Linux it mounts them with the system's setuid `fusermount3`.
#
# Upstream's release builds: a build from source calls itself "(devel)", and
# ovnfs compares versions between its daemon and its commands and installs its
# own version on the hosts it sends a checkout to.
{
  lib,
  stdenvNoCC,
  fetchurl,
}:
let
  version = "0.13.7";

  sources = {
    x86_64-linux = fetchurl {
      url = "https://github.com/stencil-hq/ovnfs/releases/download/v${version}/ovnfs_${version}_linux_amd64.tar.gz";
      hash = "sha256-oaLfbFs3J1BDwz2WMa9LxlNd5RX1KZfCJaiGD4DlYfA=";
    };

    aarch64-darwin = fetchurl {
      url = "https://github.com/stencil-hq/ovnfs/releases/download/v${version}/ovnfs_${version}_darwin_arm64.tar.gz";
      hash = "sha256-I8QO+d5WBvwvXp50HrwgV33tor0IZ5/SRLkVyXUQb+0=";
    };
  };
in
stdenvNoCC.mkDerivation {
  pname = "ovnfs";
  inherit version;

  src =
    sources.${stdenvNoCC.hostPlatform.system}
      or (throw "Unsupported ovnfs system: ${stdenvNoCC.hostPlatform.system}");
  sourceRoot = ".";

  dontConfigure = true;
  dontBuild = true;
  # A static binary on Linux, a signed one on macOS.
  dontFixup = true;

  installPhase = ''
    runHook preInstall

    install -Dm755 ovnfs "$out/bin/ovnfs"

    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck

    HOME="$TMPDIR" "$out/bin/ovnfs" version | grep -F "v${version}"

    runHook postInstallCheck
  '';

  meta = {
    description = "Copy-on-write checkouts of any folder, for agents";
    homepage = "https://github.com/stencil-hq/ovnfs";
    license = lib.licenses.mit;
    mainProgram = "ovnfs";
    platforms = builtins.attrNames sources;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
