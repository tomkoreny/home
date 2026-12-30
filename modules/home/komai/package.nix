{
  lib,
  stdenv,
  src,
  version,
  meta,
  fetchFromGitHub,
  fetchurl,
  cmake,
  ninja,
  pkg-config,
  python3,
  cargo,
  rustc,
  rustPlatform,
  corrosion,
  qt6Packages,
  kdsingleapplication,
  gst_all_1,
  libnice,
  libxcb,
  xcbutilwm,
  pipewire,
  sqlite,
  aws-lc,
  libsecret,
  hicolor-icon-theme,
}:
let
  qt6 = qt6Packages;
  # Upstream pins these build-time downloads in two small YAML manifests.
  # Read their quoted scalar fields without a build during flake evaluation.
  field =
    text: key:
    let
      matches = lib.filter (m: m != null) (
        map (line: builtins.match ''[ ]*${key}: "([^"]+)"[ ]*'' line) (lib.splitString "\n" text)
      );
    in
    assert lib.length matches == 1;
    builtins.head (builtins.head matches);
  asset =
    text: prefix:
    let
      version = field text "version";
      url = lib.replaceStrings [ "{version}" ] [ version ] (field text "${prefix}url");
    in
    fetchurl {
      inherit url;
      sha256 = field text "${prefix}sha256";
    };
  emojiLock = builtins.readFile (src + "/bin/emoji/sources.lock.yml");
  sections = lib.splitString "\ncldr:\n" emojiLock;
  unicode = asset (builtins.head sections) "";
  cldr = builtins.elemAt sections 1;
  annotations = asset cldr "annotations_";
  derived = asset cldr "derived_";
  callLock = builtins.readFile (src + "/bin/element-call/sources.lock.yml");
  call = asset callLock "";
  cargoLock = src + "/src/rust/Cargo.lock";
  bridgeVersion =
    (lib.findFirst (p: p.name == "cxxbridge-cmd") (throw "Komai Cargo.lock has no cxxbridge-cmd")
      (builtins.fromTOML (builtins.readFile cargoLock)).package
    ).version;
  litehtml = fetchFromGitHub {
    owner = "litehtml";
    repo = "litehtml";
    tag = "v0.10";
    hash = "sha256-OPyluMC7dSVvS4/tFNzeogOT6elA7paW3duTR+8/VuE=";
  };
  qtkeychain = fetchFromGitHub {
    owner = "frankosterfeld";
    repo = "qtkeychain";
    tag = "0.18.0";
    hash = "sha256-w24onP87qtV8/KQkK6iKEOYv4DwR4G8daJQ/PU/yXo4=";
  };
in
assert lib.versionAtLeast qt6.qtdeclarative.version "6.11.2";
assert lib.trim (builtins.readFile (src + "/VERSION.txt")) == version;
stdenv.mkDerivation {
  pname = "komai";
  inherit src version;
  cargoRoot = "src/rust";
  cargoDeps = rustPlatform.importCargoLock { lockFile = cargoLock; };
  nativeBuildInputs = [
    cmake
    ninja
    pkg-config
    python3
    cargo
    rustc
    corrosion
    rustPlatform.cargoSetupHook
    rustPlatform.bindgenHook
    qt6.qttools
    qt6.wrapQtAppsHook
  ];
  buildInputs = [
    qt6.qtbase
    qt6.qtdeclarative
    qt6.qtimageformats
    libsecret
    qt6.qtmultimedia
    qt6.qtsvg
    qt6.qtwayland
    qt6.qtwebchannel
    qt6.qtwebengine
    kdsingleapplication
    libxcb
    xcbutilwm
    pipewire
    hicolor-icon-theme
    sqlite
    aws-lc
    gst_all_1.gstreamer
    gst_all_1.gst-plugins-base
    gst_all_1.gst-plugins-bad
    (gst_all_1.gst-plugins-good.override { qt6Support = true; })
    gst_all_1.gst-libav
    libnice
  ];
  cmakeFlags = [
    "-DBUILD_TESTING=OFF"
    "-DCPM_USE_LOCAL_PACKAGES=ON"
    "-DCPM_LOCAL_PACKAGES_ONLY=ON"
    "-DCPM_litehtml_SOURCE=${litehtml}"
    "-DCPM_qt6keychain_SOURCE=${qtkeychain}"
  ];
  postPatch = ''
    rm rust-toolchain.toml
    # Since Cargo 1.100, the `cargo install` in preConfigure follows the
    # Cargo.lock packed in the crate, whose versions are not the ones vendored
    # from Komai's own lock. Without the file Cargo takes the vendored ones.
    rm "$cargoDepsCopy/cxxbridge-cmd-${bridgeVersion}/Cargo.lock"
    # Cargo uses Nix's shared libraries. Corrosion imports its static archive
    # into the C++ executable but doesn't propagate these native link targets.
    cat >> CMakeLists.txt <<'CMAKE'
    pkg_check_modules(RustNative REQUIRED IMPORTED_TARGET sqlite3 libcrypto-awslc)
    target_link_libraries(komai PRIVATE PkgConfig::RustNative)
    CMAKE
    cache=var/emoji/cache/${builtins.substring 0 16 (builtins.hashString "sha256" emojiLock)}
    mkdir -p "$cache/unicode" "$cache/npm" var/element-call/${field callLock "version"}
    ln -s ${unicode} "$cache/unicode/emoji-test.txt"
    ln -s ${annotations} "$cache/npm/${annotations.name}"
    ln -s ${derived} "$cache/npm/${derived.name}"
    ln -s ${call} var/element-call/${field callLock "version"}/element-call-embedded-${field callLock "version"}.tgz
  '';
  preConfigure = ''
    export HOME="$TMPDIR" CARGO_NET_OFFLINE=true
    cargo install --offline --version '=${bridgeVersion}' --root "$TMPDIR/bridge" cxxbridge-cmd
    export PATH="$TMPDIR/bridge/bin:$PATH"
  '';
  preFixup = ''
    # The desktop session sets QT_STYLE_OVERRIDE=kvantum for Qt Widgets apps.
    # Qt Quick Controls takes that value as its own style, cannot import a
    # "kvantum" QML module and leaves every Komai window blank.
    qtWrapperArgs+=(--unset QT_STYLE_OVERRIDE
      --set KOMAI_EXECUTABLE_PATH "$out/bin/komai"
      --prefix GST_PLUGIN_SYSTEM_PATH_1_0 : "$GST_PLUGIN_SYSTEM_PATH_1_0")
  '';
  meta = meta // {
    platforms = [ "x86_64-linux" ];
  };
}
