{
  pkgs,
  inputs,
  ...
}:
let
  # Import shared configuration from lib/common
  common = import ../../../lib/common { };

  # Shortcuts for frequently used values
  inherit (common.user) name fullName;
  homeDir = common.user.homeDir { isDarwin = true; };
  homeManagerApps = "${homeDir}/Applications/Home Manager Apps";

  # nix-homebrew reads the brew version from *its own* flake.lock, so with
  # `inputs.brew-src.follows` the label would describe the wrong tree. Derive it
  # from our lock instead.
  brewVersion =
    (builtins.fromJSON (builtins.readFile ../../../flake.lock)).nodes.brew-src.original.ref;

  # nix-homebrew embeds that version with `sed -e 's/^HOMEBREW_VERSION=.*/…/'`,
  # but brew 6 only assigns HOMEBREW_VERSION indented inside a conditional, so
  # the sed matches nothing and `brew --version` degrades to the git-less
  # fallback ">=4.3.0 (shallow or no git repository)". Pin it right after the
  # git-based detection: an accurate version is what makes a CLI/tap skew like
  # the unreadable-formula failures diagnosable.
  brewSource = pkgs.runCommand "brew-${brewVersion}" { } ''
    cp -R ${inputs.brew-src} $out
    chmod -R u+w $out
    substituteInPlace $out/Library/Homebrew/brew.sh \
      --replace-fail 'set-homebrew-version-from-git' 'set-homebrew-version-from-git''\nHOMEBREW_VERSION="${brewVersion}"'
  '';

  # Xcode and the Android SDK, for everything that builds for Apple or
  # Android. Set twice below because the two reach different programs:
  # launchd's variables go to apps started from the Dock or Finder,
  # environment.variables to shells.
  devEnv = {
    DEVELOPER_DIR = "/Applications/Xcode.app/Contents/Developer";
    # The MacOSX SDK: anything compiling for this host needs it, and the
    # iPhoneOS SDK breaks such builds. Point mobile toolchains at the
    # iPhoneOS SDK explicitly where needed instead.
    SDKROOT = "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk";
    # The SDK the android-commandlinetools cask keeps. Android Studio's own,
    # ~/Library/Android/sdk, does not exist on this Mac.
    ANDROID_SDK_ROOT = "/opt/homebrew/share/android-commandlinetools";
    ANDROID_HOME = "/opt/homebrew/share/android-commandlinetools";
  };
in
{
  # Every half hour: pull the configuration CI validated and activate it.
  # (Every directory under modules/darwin is imported by autoModules in
  # flake.nix; these lines only switch the ones this host uses on.)
  tomkoreny.darwin.auto-upgrade.enable = true;
  # T-Mobile IPsec tunnel (strongSwan) + its sops secret
  tomkoreny.darwin.vpn.enable = true;
  # Always-on split-tunnel WireGuard link (10.71.71.2, internal routes only).
  tomkoreny.darwin.wireguard.enable = true;
  # Borrow the missing IP family from home. Only IPv4 switches affect strongSwan.
  tomkoreny.darwin.home-tunnel = {
    enable = true;
    restartOnSwitch = [ "org.nixos.strongswan" ];
  };
  # Tern's sessions here, for the phone and for Tern on NixOS.
  tomkoreny.darwin.tern-remote.enable = true;
  # Local I2P proxies and a stable, sops-backed Yggdrasil identity.
  tomkoreny.darwin.privacy-networks.enable = true;
  # Weekly: drop Nix generations older than 14 days, then collect garbage.
  tomkoreny.darwin.nix-gc.enable = true;
  # restic to the homelab's MinIO whenever the Mac is home and on power; the
  # bar warns when it fails or a week passes without one.
  tomkoreny.darwin.backup = {
    enable = true;
    # All of iCloud Drive: the last one is every other folder in it.
    icloudPaths = map (folder: "${homeDir}/${folder}") [
      "Desktop"
      "Documents"
      "Library/Mobile Documents"
    ];
    # macOS denies restic these system-generated files even with Full Disk
    # Access. Keep neighbouring user data, including Maps reports and
    # Calendar attachments, subject to the normal completeness check.
    exclude = [
      # 32 GiB that can be downloaded again.
      "${homeDir}/Desktop/The Batman (2022) WEBDL-2160p.mkv"
    ]
    ++ map (path: "${homeDir}/Library/${path}") [
      "Biome/streams/restricted/AppleIntelligence.Reporting.SafetyGuardrails/local"
      "Biome/streams/restricted/AppleIntelligence.Reporting.SafetyOverrides/local"
      "Biome/streams/restricted/Safari.PageLoad/local"
      "Daemon Containers/*/Data/com.apple.milod/milo.db"
      "Daemon Containers/*/Data/com.apple.milod/milo.db-wal"
      "Daemon Containers/*/Data/com.apple.milod/milo.db-shm"
      "DuetExpertCenter/ATXAppPredictionMicroLocation"
      "DuetExpertCenter/_ATXAppLaunchLocation"
      "Group Containers/group.com.apple.CoreSpeech/Caches/onDeviceCompilationCaches"
      "Metadata/CoreSpotlight/DocumentProcessing/PipelineStorage/*/Journals"
      "Metadata/CoreSpotlight/NSFileProtectionComplete/index.spotlightV3"
      "Metadata/CoreSpotlight/NSFileProtectionCompleteUnlessOpen/index.spotlightV3"
    ];
  };
  # The updater Teams depends on; Homebrew's Teams cask leaves it out.
  tomkoreny.darwin.microsoft-autoupdate.enable = true;
  # Avoid collisions with pre-existing manual backups like ~/.ssh/config.bak.
  home-manager.backupFileExtension = "hm-bak";

  environment.systemPackages = [
    # rustup manages its own rustc/cargo toolchains; do not also install
    # pkgs.rustc or the two collide in the profile.
    pkgs.rustup
  ];

  # Determinate manages the Nix daemon and /etc/nix/nix.conf on this host.
  # Disable nix-darwin's native Nix management to avoid activation conflicts.
  nix.enable = false;

  networking.hostName = "macos";
  networking.knownNetworkServices = [
    "Wi-Fi"
    "Thunderbolt Bridge"
  ];
  system = {
    # Used for backwards compatibility, please read the changelog before changing.
    # $ darwin-rebuild changelog
    stateVersion = 5;
    defaults = {
      CustomUserPreferences = {
        "com.apple.controlcenter" = {
          "NSStatusItem Preferred Position Battery" = 213;
          "NSStatusItem Preferred Position BentoBox" = 147;
          "NSStatusItem Preferred Position BentoBox-0" = 133;
          "NSStatusItem Preferred Position FocusModes" = 304;
          "NSStatusItem Preferred Position NowPlaying" = 304;
          "NSStatusItem Preferred Position WiFi" = 175;
          "NSStatusItem Visible BentoBox" = true;
          "NSStatusItem Visible FaceTime" = false;
          "NSStatusItem VisibleCC Battery" = true;
          "NSStatusItem VisibleCC BentoBox-0" = true;
          "NSStatusItem VisibleCC Clock" = true;
          "NSStatusItem VisibleCC FocusModes" = true;
          "NSStatusItem VisibleCC NowPlaying" = true;
          "NSStatusItem VisibleCC WiFi" = true;
        };
        "com.apple.Siri" = {
          StatusMenuVisible = false;
        };
        # Square window corners (undocumented AppKit override; 0.1 is the
        # value reported to give square corners). Measured square after a
        # relaunch: Notes, Finder, Element (Electron). Apps pick it up only
        # when relaunched.
        NSGlobalDomain = {
          NSConvolutionOverride1 = 0.1;
        };
        "com.apple.Spotlight" = {
          MenuItemHidden = true;
        };
        "com.pilotmoon.scroll-reverser" = {
          InvertScrollingOn = true;
          ReverseMouse = true;
          ReverseTrackpad = false;
          ReverseX = false;
          ReverseY = true;
        };
      };
      controlcenter = {
        AirDrop = false;
        BatteryShowPercentage = false;
        Bluetooth = false;
        Display = false;
        FocusModes = true;
        NowPlaying = true;
        Sound = false;
      };
      dock = {
        # Apps Nix builds are linked into homeManagerApps; one of them listed
        # under /Applications opens a stale copy from before it moved to Nix.
        persistent-apps = [
          "/Applications/Helium.app"
          "/Applications/Search.app"
          "${homeManagerApps}/Betterbird.app"
          "/Applications/Element.app"
          "/System/Applications/Calendar.app"
          "/System/Applications/Notes.app"
          "${homeManagerApps}/Ghostty.app"
          "${homeManagerApps}/Herdr.app"
          "/Applications/Claude.app"
          "${homeManagerApps}/WebStorm.app"
          "${homeManagerApps}/DataGrip.app"
          "/Applications/Zed.app"
          "/Applications/Original Prusa Drivers/PrusaSlicer.app"
          "/Applications/Bitwarden.app"
          "/Applications/OrbStack.app"
        ];
        autohide = true;
        magnification = false;
        minimize-to-application = true;
        show-process-indicators = true;
        show-recents = false;
        tilesize = 44;
      };
      # AeroSpace (modules/home/aerospace) hides windows on inactive
      # workspaces in a screen corner; grouping by app keeps Mission Control
      # usable with those windows, per the AeroSpace guide.
      dock.expose-group-apps = true;
      # "Displays have separate Spaces" off: AeroSpace's guide reports focus
      # and performance bugs with it on. Takes effect after the next logout.
      spaces.spans-displays = true;
      menuExtraClock = {
        Show24Hour = true;
        ShowAMPM = false;
        ShowDate = 0;
        ShowDayOfWeek = true;
      };
    };
    primaryUser = name;
  };

  # The platform the configuration will be used on.
  nixpkgs.hostPlatform = "aarch64-darwin";
  # aarch64-darwin's pnpm dependency hash for typescript-language-server and
  # the diff-cover test skip; see overlays/.
  nixpkgs.overlays = [
    (import ../../../overlays/typescript-language-server.nix)
    (import ../../../overlays/diff-cover.nix)
  ];

  # Reverse the mouse wheel but not the trackpad: macOS has a single
  # `com.apple.swipescrolldirection` for both, so per-device inversion needs an
  # event tap. ReverseMouse/ReverseTrackpad in CustomUserPreferences above do
  # exactly that, leaving the trackpad on natural scrolling.
  #
  # Launch the LSUIElement binary directly rather than shelling out to `open`.
  # The `open` form exited 1 at login and, with RunAtLoad as the only trigger,
  # was never retried, so the tap stayed dead for the whole session (`launchctl
  # print`: runs = 1, last exit code = 1). Why `open` failed was never pinned
  # down; launching the binary directly removes it from the path entirely and
  # lets KeepAlive restart the app if the tap dies.
  #
  # The tap also needs Accessibility + Input Monitoring, which is TCC state:
  # not declarable without a PPPC profile, so it is granted by hand once.
  launchd.user.agents.scroll-reverser.serviceConfig = {
    ProgramArguments = [ "/Applications/Scroll Reverser.app/Contents/MacOS/Scroll Reverser" ];
    ProcessType = "Interactive";
    RunAtLoad = true;
    KeepAlive = true;
  };

  launchd.user.envVariables = devEnv;
  environment.variables = devEnv;

  sops = {
    age = {
      keyFile = "${homeDir}/.config/sops/age/keys.txt";
      sshKeyPaths = [ ];
    };
    gnupg.sshKeyPaths = [ ];
  };

  users.knownUsers = [ name ];
  users.users.${name} = {
    uid = 501;
    description = fullName;
    home = homeDir;
    shell = pkgs.bashInteractive;
    # tom@nixos, for Herdr's "macos" machine on NixOS (the macos-ygg alias in
    # modules/home/ssh).
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEL+ZoEJf5oFRRFbWHZoMV7nsV/qYqjvCMtQP1J/jghU tom@nixos"
    ];
  };

  # Remote Login, so Herdr on NixOS can attach this Mac's sessions. launchd
  # owns sshd's socket and listens on every interface, including untrusted
  # Wi-Fi and the public Yggdrasil overlay, so only public keys are accepted,
  # matching the NixOS host, and only the keys declared above: without
  # `AuthorizedKeysFile none`, sshd also accepts whatever is in
  # ~/.ssh/authorized_keys, where an undeclared key sat until 2026-11-14. Tern's
  # remote service does read that file (modules/darwin/tern-remote).
  services.openssh = {
    enable = true;
    extraConfig = ''
      PermitRootLogin no
      PasswordAuthentication no
      KbdInteractiveAuthentication no
      AuthorizedKeysFile none
    '';
  };

  # Touch ID for sudo, declaratively: /etc/pam.d/sudo was patched imperatively
  # (pam_tid ahead of `auth include sudo_local`), which macOS updates revert.
  # pam_reattach is what makes it work from tmux at all: the tmux server is
  # detached from the Aqua session, so pam_tid alone cannot show its prompt and
  # falls through to the password prompt.
  security.pam.services.sudo_local = {
    reattach = true;
    touchIdAuth = true;
  };

  # One authentication per `sw`: nh elevates once up front, then Homebrew's
  # casks shell out to sudo again minutes later (pkg receipts, LaunchAgents
  # under /Library) from a different tty, which re-prompted every time with
  # sudo's 5-minute per-tty default.
  security.sudo.extraConfig = ''
    Defaults:${name} timestamp_timeout=30
    Defaults:${name} !tty_tickets
  '';
  nix-homebrew = {
    enable = true;

    # Ships the brew tree from our `brew-src` input, labelled to match.
    package = brewSource // {
      version = brewVersion;
    };

    # Owner of the Homebrew prefix.
    user = name;
    taps = {
      "homebrew/homebrew-core" = inputs.homebrew-core;
      "homebrew/homebrew-cask" = inputs.homebrew-cask;
      "puma/homebrew-puma" = inputs.puma-rails;
      "sikarugir-app/homebrew-sikarugir" = inputs.sikarugir-tap;
    };

    # Only the taps above exist: `brew tap` cannot add another.
    mutableTaps = false;
  };

  homebrew = {
    enable = true;
    onActivation.upgrade = true;
    onActivation.extraFlags = [
      # Overwrite pre-existing app bundles and binaries when a declarative cask collides.
      "--force"
    ];
    casks = [
      # Development
      "android-commandlinetools"
      "android-platform-tools"
      "arduino-ide"
      "flutter"
      "kicad"
      "temurin"
      "vscodium"
      "zed"

      # Browsers
      "helium-browser"
      "search-browser"
      "tor-browser"
      "zen"

      # Communication. Discord is the Nix build with Vencord
      # (modules/home/packages).
      {
        # The cask is flagged auto_updates, so plain `brew upgrade` skips it;
        # greedy keeps it current since Element's in-app updater is disabled
        # (see modules/home/element).
        name = "element";
        greedy = true;
      }
      # Not greedy: the cask is flagged auto_updates, and upgrading it through
      # brew uninstalls Teams' system packages with sudo, which the unattended
      # auto-upgrade agent cannot do. Teams updates itself through Microsoft
      # AutoUpdate, which this cask leaves out of Teams' installer and
      # modules/darwin/microsoft-autoupdate installs.
      "microsoft-teams"
      "notion"
      "signal"

      # Productivity
      "shottr"
      "xnapper"

      # Infrastructure / Remote
      "anydesk"
      "bitwarden"
      "home-assistant"
      "orbstack"
      "rustdesk"
      "teamviewer"
      "wifiman"

      # Media & Entertainment
      "curseforge"
      "multiviewer"
      "spotify"
      "vlc"

      # Gaming compatibility
      "sikarugir"

      # AI
      "claude"

      # Hardware
      "raspberry-pi-imager"
      "prusaslicer"
      "scroll-reverser"
      # Caps Lock as the AeroSpace modifier (config in modules/home/aerospace).
      # The cask runs upstream's installer; nix-darwin's module rebuilds the
      # driver layout by hand instead.
      "karabiner-elements"
    ];
    masApps = {
      "DaVinci Resolve" = 571213070;
    };
    # Keep brews for services (redis/puma-dev), version managers
    # (rbenv/nodenv), and mac-specific bits; plain CLI tools live in
    # modules/home/packages/default.nix as nix packages instead.
    brews = [
      # Ruby / Rails
      "cocoapods"
      "rbenv"
      "ruby-build"
      "puma/puma/puma-dev"

      # Node. The node a shell gets is the one in the Nix profile
      # (modules/home/packages); nodenv is for projects that pin another.
      "nodenv"

      # Web / Servers
      "caddy"

      # Databases
      "redis"

      # Libraries. libmagic is loaded at run time by python-magic; the
      # desktop builds of the LVGL projects ask cmake for SDL2.
      "libmagic"
      "libyaml"
      "libsodium"
      "sdl2-compat"
      "vips"

      # Build tools. Homebrew's cmake searches /opt/homebrew for libraries
      # such as the ones above; the one in nixpkgs searches only the SDK and
      # /usr/local.
      "cmake"
      "ninja"

      # Tools
      "sshpass"
      "wakeonlan"

      # Hardware
      "picotool"
    ];
  };
}
