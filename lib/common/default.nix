# Shared configuration values used across NixOS and Darwin
# This reduces duplication and provides a single source of truth
#
# Usage in system configs:
#   let common = import ../../../lib/common {}; in { ... }
#
# Then access: common.user.name, common.network.upstreamDns, etc.
{
  lib ? null,
  ...
}:
rec {
  # User identity - used in git config, user definitions, etc.
  user = {
    name = "tom";
    fullName = "Tom Koreny";
    email = "tom@tomkoreny.com";

    # Platform-specific home directory
    homeDir =
      {
        isDarwin ? false,
      }:
      if isDarwin then "/Users/${user.name}" else "/home/${user.name}";
  };

  # Network configuration
  network = {
    # Upstream DNS resolver (Cloudflare) that dnsmasq and Docker forward to
    upstreamDns = "1.1.1.1";
  };

  # OMP voice (dictation, live mode, TTS) on NixOS while the MacBook's Herdr
  # is connected to it: the TUI attached, or the Herdr app's herdr-core
  # running. The Mac serves its microphone and speakers with PulseAudio; SSH
  # reverse-forwards that socket to NixOS; the NixOS `omp` wrapper lists it
  # before the local server, so voice follows the Mac while the forward is
  # live and falls back to NixOS audio once it is gone.
  ompVoice = {
    # PULSE_RUNTIME_PATH of the Mac server. PulseAudio creates it 0700 and
    # listens on `native` inside, which keeps the anonymous socket private.
    macRuntimeDir = "${user.homeDir { isDarwin = true; }}/.local/state/omp-voice-pulse";
    # Where NixOS sshd binds the forwarded socket: tom's runtime dir (uid 1000).
    nixosSocket = "/run/user/1000/omp-voice-pulse.sock";
  };

  # macOS auto-upgrade (modules/darwin/auto-upgrade). The launchd agent logs
  # every run to `log` and records each finished run's outcome in
  # `statusFile`, which the bar's upgrade warning (modules/home/mac-bar) reads.
  darwinAutoUpgrade = {
    log = "${user.homeDir { isDarwin = true; }}/Library/Logs/auto-upgrade.log";
    statusFile = "${user.homeDir { isDarwin = true; }}/.local/state/auto-upgrade/status.json";
  };

  # macOS backup (modules/darwin/backup). Its jobs log to `log` and record
  # each finished run's outcome in `statusFile`, in the shape above, which the
  # bar's backup warning reads.
  darwinBackup = {
    log = "/var/log/mac-backup.log";
    statusFile = "/var/db/mac-backup/status.json";
  };

  # Public Yggdrasil peers shared by the Mac and NixOS. Both hosts dial the
  # same nearby nodes, so Mac-to-NixOS traffic crosses one relay close to
  # both instead of a US node (~270 ms round trip before this list). Picked
  # from github.com/yggdrasil-network/public-peers by TCP connect time
  # measured 2026-09-28 (Mac on phone hotspot / NixOS on Starlink):
  #   Warsaw, Skhron      61 / 15 ms
  #   Prague, vpsFree     30 / 53 ms
  #   Vienna, marekjm     42 / 43 ms
  # Falkenstein (mkg20001) listens on 443, so the overlay still comes up on
  # networks that only allow web ports (2026-09-29: a Wi-Fi that blocked
  # 8884, 993 and 65534 left the Mac with no peer and Herdr reconnecting).
  # `?key=` pins the peer's public key where the list publishes one.
  yggdrasil.publicPeers = [
    "tls://waw01.yggdrasil.hosted-by.skhron.eu:8884?key=030602cee88a761c68f5f14e1dad430f25238a703b69dc382321a38f833035b0"
    "tls://37.205.14.171:993?key=0009e16b9e3afe7b13c3612560410434d3dfc70c8a8a0a63e51e0470cb8124f6"
    "tls://109.176.250.101:65534"
    "tls://ygg.mkg20001.io:443"
  ];

  # The homelab gateway (homeGateway below) comes on top. Both hosts peer with
  # it on purpose: it allowlists both keys, gives NixOS a direct path home and
  # carries the Mac's fallback tunnel.
  yggdrasil.peers = yggdrasil.publicPeers ++ [ homeGateway.yggdrasil.peer ];

  # Each host's Yggdrasil address. Yggdrasil derives it from the node's key
  # (secrets/yggdrasil/*-private.pem) and drops packets whose source address
  # does not match the sending node's key, so a packet from one of these
  # addresses came from that host. Read one with `sudo yggdrasilctl getself`.
  yggdrasil.addresses = {
    macos = "200:4c70:83f0:269e:e54c:525e:5ebf:39de";
    nixos = "204:f4f4:6226:ebeb:780b:1c4a:847e:4bbc";
    # The BMW's Raspberry Pi (car-display), its key in /etc/yggdrasil/yggdrasil.conf there.
    car = "200:9618:50ee:9b86:54f5:c8a1:980d:271c";
    # Terka's MacBook. Its key was made there at the first activation and is
    # only on its disk, so a reinstalled Mac has a new address, which
    # scripts/setup-terka-mac.sh prints.
    terka = "200:7568:7ce4:a03c:654d:c711:1dcf:77c2";
  };

  # Terka's MacBook (systems/aarch64-darwin/terka), the `terka` of Hermes'
  # gate, which reaches it with a key of its own (the terka-ygg alias in
  # modules/home/ssh).
  terkaMac = {
    user = "terka";
    relayPublicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHKlaZ4EE6ITt208t4WrHoDqeAZ4GsZ1Z8D6Q1ac+Hr4 terka-relay@nixos";
    # Its ssh host key, printed beside the address. ssh accepts no other.
    hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIG3Ker5TEcMOd7zsSmT45khFtgfKWBvy9LADwR+K9F2E";
  };

  # Tom's Rex server on NixOS, which the Mac reaches at this endpoint
  # (modules/home/rex, modules/nixos/rex). Plain HTTP is enough: Yggdrasil
  # encrypts the traffic between the two addresses.
  rex = {
    port = 7297;
    endpoint = "http://[${yggdrasil.addresses.nixos}]:${toString rex.port}";
  };

  # The homelab ygg-gateway pod carries either missing IP family over
  # WireGuard. The tunnel addresses survive public prefix changes.
  homeGateway = {
    # Private A record shared by *.home.tomkoreny.com.
    ingress = "10.11.0.20";
    yggdrasil = {
      # AAAA-only name for the gateway's IPv6 LoadBalancer VIP; UDP 443.
      peer = "quic://ygg.tomkoreny.com:443?key=3b6a99126b3d672594dec98b059a87de771d294710b4d356c3bec8564328ab01";
      address = "202:24ab:376c:a614:c6d3:5909:b3a7:d32b";
    };

    wireguard = {
      port = 51820;
      # Reached over Yggdrasil only; the gateway has no public WireGuard port.
      endpoint = "[${homeGateway.yggdrasil.address}]:${toString homeGateway.wireguard.port}";
      publicKey = "kc3b2qe9zMbsTa5ymcds2JAuYlD7lP3v6rp7KHB05g4=";

      # Tunnel addresses. The gateway knows the Mac as one peer:
      #   macos: YimFoZzzpO0Qs74CsWynh30TmcDORM8c9xpHr43+Ki4=
      addresses = {
        gateway = [
          "10.72.72.1/24"
          "fd8c:9e21:7a62:72::1/64"
        ];
        macos = [
          "10.72.72.2/32"
          "fd8c:9e21:7a62:72::2/128"
        ];
      };
    };
  };

  # Split-tunnel WireGuard link to the internal network.
  #
  # Only the two internal prefixes below are pushed through the tunnel, so the
  # link can stay up permanently without hijacking the default route: general
  # internet traffic keeps using the local uplink.
  #
  # Each host needs its OWN keypair and tunnel address. WireGuard tracks one
  # endpoint per peer, so two machines sharing an identity make the server flip
  # the endpoint back and forth on every handshake and neither stays reachable.
  wireguard = {
    interface = "wg0";
    listenPort = 51820;

    server = {
      publicKey = "r6AaGc3TW7JdpToewFbjhVjfQbXrFaVhKLAmOhpFajk=";
      endpoint = "176.97.247.247:13279";
      # Internal-only prefixes: the tunnel subnet plus the one reachable host.
      allowedIPs = [
        "192.168.22.106/32"
        "10.71.71.0/24"
      ];
    };

    # Tunnel addresses, one per host; the matching public keys are configured
    # server-side as separate peers.
    #   macos: dSrABixgeKzUBYfPtuioOsMO385m+5VUlrWb4h5CU3I=
    #   nixos: MLXa03vU+pZoKgpfiaClWGqSXNh0OJr625D0GPFFaxI=
    addresses = {
      macos = "10.71.71.2/32";
      nixos = "10.71.71.3/32";
    };
  };

  # Docker daemon configuration
  docker = {
    # Insecure registries (internal harbor, etc.)
    insecureRegistries = [ "harbor.acho.loc:443" ];

    # DNS options for containers
    dnsOpts = [ "ndots:0" ];

    # Generate address pools programmatically (requires lib)
    # Usage: common.docker.addressPools lib
    addressPools =
      l:
      l.genList (i: {
        base = "172.${toString (17 + i)}.0.0/16";
        size = 24;
      }) 10;
  };

  # Stylix theme base configuration
  # Usage: common.stylix.base // { fonts.sizes = ...; }
  stylix = {
    # Shared wallpaper (relative to this file)
    wallpaper = ./wallpaper.png;
    # Single source of truth for theme colors; see docs/theming.md.
    background = "#000000";
    accent = "#219fff";
    # Light-mode counterpart of the accent, for the few surfaces that follow the
    # system appearance instead of being dark-only (Catppuccin Latte flavors).
    # Same hue, darkened 30% (`accent` mixed 70% with black): `accent` scores
    # 7.5:1 on the true-black background but only 2.5:1 on Latte's base, while
    # this reaches 4.7:1. See docs/theming.md.
    accentLight = "#176fb3";
    # `accent` behind an alpha byte, as Qt's "#AARRGGBB" (prefix "#") takes it.
    # `alpha` is two hex digits.
    accentWithAlpha = prefix: alpha: prefix + alpha + builtins.substring 1 6 stylix.accent;

    # A Ghostty theme (`programs.ghostty.themes.<name>`) as "#rrggbb" strings
    # and an ordered 16-entry `ansi` list, for apps that take the same terminal
    # colours in a format of their own. Stylix writes its colours without "#",
    # and the option wraps single values in a list.
    terminalColors =
      lib: theme:
      let
        hexOf = value: "#" + lib.removePrefix "#" (lib.head (lib.toList value));
        slot = entry: lib.toInt (lib.head (lib.splitString "=" entry));
      in
      {
        background = hexOf theme.background;
        foreground = hexOf theme.foreground;
        selection = hexOf theme.selection-background;
        cursor = hexOf theme.cursor-color;
        ansi = map (entry: hexOf (lib.last (lib.splitString "=" entry))) (
          lib.sort (a: b: slot a < slot b) theme.palette
        );
      };

    # Core theme settings (shared across all platforms)
    # Takes no `pkgs`: the scheme is a repo-local file, so evaluating a
    # x86_64-linux home from an aarch64-darwin machine no longer has to realise
    # that platform's base16-schemes derivation just to read one YAML file.
    # base16.nix reads the scheme with builtins.readFile, so a store path from
    # `pkgs.base16-schemes` turns theming into cross-system import-from-derivation
    # and breaks `nix flake check` on every nixpkgs bump.
    base = {
      enable = true;
      polarity = "dark";
      base16Scheme = ./catppuccin-mocha.yaml;
      override = {
        base00 = stylix.background; # OLEDpuccin - true black
        base0D = stylix.accent; # Unified blue/accent color
      };
      opacity = {
        applications = 1.0;
        terminal = 1.0;
        desktop = 1.0;
        popups = 1.0;
      };
    };

    # Shared fonts (used everywhere)
    fonts = pkgs: inputs: {
      monospace = {
        package = pkgs.nerd-fonts.jetbrains-mono;
        name = "JetBrainsMono Nerd Font Mono";
      };
      sansSerif = {
        package = inputs.apple-fonts.packages.${pkgs.stdenv.hostPlatform.system}.sf-pro-nerd;
        name = "SFProDisplay Nerd Font";
      };
      serif = {
        package = inputs.apple-fonts.packages.${pkgs.stdenv.hostPlatform.system}.ny-nerd;
        name = "NewYork Nerd Font";
      };
    };

    # Unified font sizes (all platforms)
    fontSizes = {
      applications = 12;
      terminal = 13;
      desktop = 10;
      popups = 10;
    };

    # Cursor theme (NixOS only, Darwin uses system cursor)
    cursor = pkgs: {
      package = pkgs.rose-pine-cursor;
      name = "BreezeX-RosePine-Linux";
      size = 32;
    };
  };

  # Nix binary caches for the NixOS host. The Mac's nix.conf belongs to
  # Determinate (nix.enable is off there), so it does not read this list.
  nix = {
    substituters = [
      "https://cache.nixos.org/"
      "https://hyprland.cachix.org"
      "https://lan-mouse.cachix.org"
      # Prebuilt nix-ai-tools packages; codex is a full Rust build otherwise.
      # The cache advertises priority 30, ahead of cache.nixos.org's 40, so
      # rank it last: it should only serve the paths nobody else has.
      "https://cache.numtide.com?priority=50"
    ];
    trustedPublicKeys = [
      "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
      "hyprland.cachix.org-1:a7pgxzMz7+chwVL3/pzj6jIBMioiJM7ypFP8PwtkuGc="
      "lan-mouse.cachix.org-1:KlE2AEZUgkzNKM7BIzMQo8w9yJYqUpor1CAUNRY6OyM="
      "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
    ];
  };
}
