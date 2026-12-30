{
  lib,
  clangStdenv,
  src,
  version,
  meta,
  fetchzip,
  cmake,
  ninja,
  pkg-config,
  gettext,
  python3,
  patchelf,
  cargo,
  rustc,
  rustPlatform,
  qt6Packages,
  gst_all_1,
  pipewire,
  wayland,
  libsecret,
  libopus,
  libxtst,
  libx11,
  libxcomposite,
  libxdamage,
  libxext,
  libxfixes,
  libxrandr,
  libdrm,
  libgbm,
  libglvnd,
  libpulseaudio,
  alsa-lib,
}:
let
  qt6 = qt6Packages;
  cargoLock = src + "/Cargo.lock";
  lockedVersion =
    name:
    (lib.findFirst (p: p.name == name) (throw "Tesseract's Cargo.lock has no ${name}")
      (builtins.fromTOML (builtins.readFile cargoLock)).package
    ).version;

  # The build script of webrtc-sys-build downloads this archive unless
  # LK_CUSTOM_WEBRTC names an unpacked copy. The tag is the WEBRTC_TAG constant
  # of the webrtc-sys-build release asserted below, so move the three together.
  libwebrtc = fetchzip {
    url = "https://github.com/livekit/rust-sdks/releases/download/webrtc-a545de4/webrtc-linux-x64-release.zip";
    hash = "sha256-vPpThrBeJVzcnRWxAqZTWBPz3wOAzaZZJFG6bvKPN64=";
  };

  # Opened by name while the app runs (calls, screen sharing, sound), so they
  # are in no NEEDED entry.
  runtimeLibraries = [
    alsa-lib
    libdrm
    libgbm
    libglvnd
    libpulseaudio
    libx11
    libxcomposite
    libxdamage
    libxext
    libxfixes
    libxrandr
  ];
in
assert lockedVersion "tesseract-sdk-ffi" == version;
assert lockedVersion "webrtc-sys-build" == "0.3.21";
# libwebrtc.a is built against Chromium's libc++, whose calling convention GCC
# does not follow; webrtc-sys refuses to build with anything but clang.
clangStdenv.mkDerivation {
  pname = "tesseract-matrix";
  inherit src version;

  cargoDeps = rustPlatform.importCargoLock {
    lockFile = cargoLock;
    outputHashes."matrix-sdk-0.21.0" = "sha256-9ZtIPK2/77syHqkoefhqAcOsEYtr/cjNo5CXHwPW0ls=";
  };

  nativeBuildInputs = [
    cmake
    ninja
    pkg-config
    gettext
    python3
    patchelf
    cargo
    rustc
    rustPlatform.cargoSetupHook
    qt6.wrapQtAppsHook
  ];
  buildInputs = [
    qt6.qtbase
    qt6.qtimageformats
    qt6.qtmultimedia
    qt6.qtsvg
    libsecret
    libopus
    libxtst
    wayland
    gst_all_1.gstreamer
    gst_all_1.gst-plugins-base
    gst_all_1.gst-plugins-good
    gst_all_1.gst-libav
    pipewire
  ];

  env.LK_CUSTOM_WEBRTC = libwebrtc;

  # Build the crates' bundled AWS-LC, SQLite and jemalloc, as upstream does:
  # libwebrtc.a brings its own BoringSSL, whose symbols the system AWS-LC
  # shares and the crate's prefixed copy does not, and upstream tunes jemalloc
  # when it is compiled.
  dontCargoUseSystemLibs = true;

  cmakeFlags = [
    "-DTESSERACT_UI=qt6"
    "-DTESSERACT_BUILD_TESTS=OFF"
    # Nix's compiler wrapper already hardens; upstream's flags clash with it.
    "-DTESSERACT_ENABLE_HARDENING=OFF"
    # Upstream keeps the tree warning-free for its own compiler and Qt only.
    "-DTESSERACT_WARNINGS_AS_ERRORS=OFF"
    # No update notices: bump-pins.py moves the version.
    "-DTESSERACT_GITHUB_REPO="
  ];

  # While the browser signs in, the SDK listens on a loopback port and takes
  # the first request as the answer. moshi-hook sends `GET /` to every new
  # local port within seconds, which cancelled each sign-in. The real redirect
  # always carries a query, so turn away requests without one.
  postPatch = ''
    substituteInPlace "$cargoDepsCopy/matrix-sdk-0.21.0/src/utils/local_server.rs" \
      --replace-fail '// We only need to get the first response so we consume the' \
        'if request.uri().query().is_none() {
                    return Ok(StatusCode::NOT_FOUND.into_response());
                }

                // We only need to get the first response so we consume the'

    # Since Cargo 1.100, the `cargo install` in preConfigure follows the
    # Cargo.lock packed in the crate, whose versions are not the ones vendored
    # from Tesseract's own lock. Without the file Cargo takes the vendored ones.
    rm "$cargoDepsCopy/cxxbridge-cmd-${lockedVersion "cxxbridge-cmd"}/Cargo.lock"
  '';

  # Corrosion runs `cargo install` for cxxbridge during the build unless it
  # finds the matching version on PATH.
  preConfigure = ''
    export HOME="$TMPDIR" CARGO_NET_OFFLINE=true
    cargo install --offline --version '=${lockedVersion "cxxbridge-cmd"}' --root "$TMPDIR/bridge" cxxbridge-cmd
    export PATH="$TMPDIR/bridge/bin:$PATH"
  '';

  # The desktop session sets QT_STYLE_OVERRIDE=kvantum. Kvantum paints its own
  # dark background into Tesseract's text fields, under the dark text of
  # Tesseract's light theme.
  preFixup = ''
    qtWrapperArgs+=(--unset QT_STYLE_OVERRIDE
      --prefix GST_PLUGIN_SYSTEM_PATH_1_0 : "$GST_PLUGIN_SYSTEM_PATH_1_0")
  '';

  # After the fixup phase, which drops run paths no NEEDED entry uses.
  postFixup = ''
    patchelf --add-rpath ${lib.makeLibraryPath runtimeLibraries} "$out/bin/.tesseract-matrix-wrapped"
  '';

  # Without libsecret CMake silently builds a version that keeps the login
  # token in a plain file.
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    patchelf --print-needed "$out/bin/.tesseract-matrix-wrapped" | grep -q '^libsecret-1\.so'
    runHook postInstallCheck
  '';

  meta = meta // {
    platforms = [ "x86_64-linux" ];
  };
}
