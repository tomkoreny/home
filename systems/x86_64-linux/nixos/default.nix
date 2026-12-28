{
  lib,
  pkgs,
  config,
  ...
}:
let
  # Import shared configuration from lib/common
  common = import ../../../lib/common { };

  # Shortcuts for frequently used values
  inherit (common.network) upstreamDns;
  inherit (common.user) name fullName;

  # Where the hourly auto-upgrade takes this configuration from.
  upgradeRepo = "https://github.com/tomkoreny/home";
in
{
  # Restore this post-quantum identity before activation. SSH host keys
  # cannot replace it, and Tom's home need not be mounted yet.
  sops = {
    age = {
      keyFile = "/var/lib/sops-nix/key.txt";
      sshKeyPaths = [ ];
    };
    gnupg.sshKeyPaths = [ ];
  };

  tomkoreny.nixos = {
    # TCP tuning + IPv6 privacy-address fixes (modules/nixos is auto-imported)
    networking-fixes.enable = true;

    # T-Mobile IPsec tunnel (strongSwan) + its sops secret
    vpn.enable = true;

    # Local I2P proxies and a stable, sops-backed Yggdrasil identity.
    privacy-networks.enable = true;

    # Tom's Rex server, reachable from the Mac's Rex app over Yggdrasil only
    # (the server itself is in modules/home/rex).
    rex.enable = true;

    # Always-on split-tunnel WireGuard link (10.71.71.3, internal routes only).
    wireguard.enable = true;

    # Super+U opens connected Protect cameras in the Quickshell launcher.
    # Protect's Enhanced H.265 streams play in mpv because Helium has no HEVC
    # decoder. Inventory and stream URLs come from the local Integration API.
    unifi-cameras.enable = true;

    # Input (RemoteDesktop over libei) and AT-SPI for OMP's `computer` prelude.
    computer-use.enable = true;

    # Hermes (Matrix) can list, prompt and answer the herdr/OMP agents here
    # through an SSH forced command; see the module for what it may do. So can
    # the car's display, with its own key and only from the car's Yggdrasil address.
    hermes-herdr-gate = {
      enable = true;
      car = {
        enable = true;
        publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOqxMV1CqkFVoeon6q4ogrlwBsxnaFP+4d9DwDaQQRtB car-display@horse-rally";
        fromAddresses = [ common.yggdrasil.addresses.car ];
      };
    };

    # After a driver bump, keep new apps on the loaded module's GPU libraries
    # until reboot instead of falling back to CPU rendering.
    nvidia-driver-match.enable = true;

    # Quiet boot with the TK Plymouth splash (true black, accent mark).
    boot-splash.enable = true;

    # Extra TomAndTer GitHub Actions runner with the `homelab` label while this
    # desktop is on. The homelab cluster runner takes the jobs when it is off.
    gha-runner.enable = true;

    # iPhone messages, app notifications and contacts over Bluetooth.
    blueferry.enable = true;

    # Nightly restic backup of the homes, Secure Boot keys and Docker volumes
    # to the homelab's MinIO, which mirrors it to Backblaze B2.
    desktop-backup = {
      enable = true;
      disposableVolumes = [
        # A Composer vendor directory; reinstalled from the lock file.
        "peppolapdashboard_vendor"
        # Databases of development worktrees whose containers are gone.
        "worktree-dev-20250814-232910_postgres_data"
        "worktree-dev-20250814-232910_redis_data"
        "worktree-public-status-page-cache-fix_postgres_data"
        "worktree-public-status-page-cache-fix_redis_data"
        "worktree-test3_postgres_data"
        "worktree-test3_redis_data"
        "worktree-test4_postgres_data"
        "worktree-test4_redis_data"
      ];
      exclude = [
        # Keep the recovery kit separate from the backups it unlocks.
        "/home/tom/.local/state/age-recovery"
        # Material collected during the August 2026 Peppol HA recovery, 85 GiB.
        "/home/tom/WebstormProjects/peppol-ha-recovery"
      ];
      # A demo stack whose database and configuration are bind-mounted from
      # under ~/.cache.
      keep = [ "/home/tom/.cache/peppol-customer-relay-demo" ];
    };

    # A desktop notification when fwupd has firmware to install.
    fwupd-notify.enable = true;

    # Weekly removal of images and build cache nothing has used for a month.
    docker-cleanup.enable = true;

    # Stop containers through Docker at shutdown instead of leaving their
    # shims for systemd-shutdown to wait 90 seconds on.
    docker-stop-on-shutdown.enable = true;

    # Load the NVIDIA modules beside early boot, not ahead of sysinit.target.
    nvidia-background-load.enable = true;

    # While Deadlock runs, swap out other programs before the game.
    deadlock-memory.enable = true;

    # Do not hold logins for Home Manager when its generation is already
    # active; that run follows five minutes after boot.
    home-activation-after-boot.enable = true;
  };

  # typescript-language-server's pnpm dependency hash differs per platform, and
  # diff-cover 10.5.1 fails its tests; see overlays/.
  nixpkgs.overlays = [
    (import ../../../overlays/typescript-language-server.nix)
    (import ../../../overlays/diff-cover.nix)
  ];

  # Pull the latest pushed config and rebuild (CI keeps flake.lock fresh).
  # system.autoUpgrade provides the hourly timer and the unit; the unit's
  # script is replaced below.
  system.autoUpgrade = {
    enable = true;
    dates = "hourly";
    randomizedDelaySec = "10min";
  };

  # Ask the remote for the head of main and build exactly that commit. Left to
  # resolve the branch itself, Nix falls back to the last revision it fetched
  # whenever GitHub cannot be reached (or, with a `github:` URL, when the
  # anonymous API quota is used up), deploys that again and reports success:
  # an old commit that looks like an upgrade, and a rollback of anything newer
  # that was deployed by hand. A commit that cannot be resolved or fetched
  # fails the run instead.
  systemd.services.nixos-upgrade.script = lib.mkForce ''
    rev=$(git ls-remote ${upgradeRepo} refs/heads/main | cut -f1)
    if [[ ! $rev =~ ^[0-9a-f]{40}$ ]]; then
      echo "error: cannot resolve the main branch of ${upgradeRepo}" >&2
      exit 1
    fi
    echo "upgrading to $rev"
    exec ${config.system.build.nixos-rebuild}/bin/nixos-rebuild switch \
      --flake "git+${upgradeRepo}?ref=main&rev=$rev#nixos"
  '';

  # Let later scheduled updates retry instead of waiting forever on a stuck build.
  # Every run's outcome lands in /var/lib/nixos-upgrade-status/status.json,
  # which the Quickshell bar reads so a failing or stalled upgrade is visible
  # instead of silently leaving the system on an old generation. The record
  # names the commit the run was for, taken from the "upgrading to" line the
  # script above logs once it has resolved main; a run that stopped before
  # that line records the revision as null.
  systemd.services.nixos-upgrade.serviceConfig = {
    TimeoutStartSec = "2h";
    StateDirectory = "nixos-upgrade-status";
    ExecStopPost = pkgs.writeShellScript "record-nixos-upgrade-status" ''
      set -u
      PATH=${
        lib.makeBinPath [
          pkgs.coreutils
          pkgs.gnugrep
          pkgs.gnused
          pkgs.jq
          config.systemd.package
        ]
      }
      state="$STATE_DIRECTORY/status.json"
      now="$(date +%s)"
      last_success="$(jq -r '.lastSuccessAt // 0' "$state" 2>/dev/null || echo 0)"
      error=""
      revision="$(journalctl --no-pager -o cat _SYSTEMD_INVOCATION_ID="$INVOCATION_ID" \
        | sed -nE '/^upgrading to [0-9a-f]{40}$/{s/^upgrading to //p;q;}')"
      if [ "$SERVICE_RESULT" = success ]; then
        last_success="$now"
      else
        # Nix reports the root failure first; drop store hashes so it fits the bar.
        error="$(journalctl --no-pager -o cat _SYSTEMD_INVOCATION_ID="$INVOCATION_ID" \
          | grep -m1 -E '^[[:space:]]*error:' \
          | sed -E 's/^[[:space:]]*//; s|/nix/store/[a-z0-9]{32}-||g' || true)"
        [ -n "$error" ] || error="nixos-upgrade ended with $SERVICE_RESULT (''${EXIT_CODE:-} ''${EXIT_STATUS:-})"
      fi
      jq -n \
        --arg result "$SERVICE_RESULT" \
        --arg error "$error" \
        --argjson finishedAt "$now" \
        --argjson lastSuccessAt "$last_success" \
        --arg revision "$revision" \
        '{result: $result, error: $error, finishedAt: $finishedAt, lastSuccessAt: $lastSuccessAt,
          revision: (if $revision == "" then null else $revision end)}' \
        > "$state.tmp"
      mv "$state.tmp" "$state"
    '';
  };

  # Your configuration.
  imports = [
    # Include the results of the hardware scan.
    ./hardware-configuration.nix
    # Every directory under modules/nixos is auto-imported by flake.nix.
  ];

  # Configure swap file
  swapDevices = [
    {
      device = "/var/swapfile";
      size = 128 * 1024; # 128GB in MB
    }
  ];

  # Both NVMe disks are already enumerated in the initrd. Mount the EFI
  # partition there rather than wait for host udev to rediscover it at login.
  fileSystems."/boot".neededForBoot = true;

  boot = {
    loader = {
      systemd-boot.enable = lib.mkForce false;
      # Boot menu entries. The hourly auto-upgrade can add a dozen generations
      # a day, so five covered only a few hours of fallback.
      systemd-boot.configurationLimit = 20;
      #boot.loader.systemd-boot.netbootxyz.enable = true;
      efi.canTouchEfiVariables = true;
      # Boot the default immediately. Hold Space during startup for Windows
      # or an older NixOS generation.
      timeout = 0;
    };

    lanzaboote = {
      enable = true;
      pkiBundle = "/etc/secureboot";
      # Auto-enroll Secure Boot keys via systemd-boot on next boot (requires
      # firmware to be in Setup Mode at that boot). includeMicrosoftKeys keeps
      # Microsoft's certs in db so the Windows bootloader still passes Secure
      # Boot validation in this dual-boot setup — without it, Windows won't boot.
      autoEnrollKeys = {
        enable = true;
        includeMicrosoftKeys = true; # default, but explicit: dual-boot needs it
        # autoReboot stays off so keys are only enrolled on a manual reboot,
        # after firmware has been put into Setup Mode.
      };
    };
    kernelParams = [
      # THESE 2 LINES ARE FIX FOR SHITTY NETWORK CARD, thanks intel
      "pcie_port_pm=off"
      "pcie_aspm.policy=performance"
      "nvme_core.default_ps_max_latency_us=0"
    ];
  };

  # The upstream idle type delays exec by up to six seconds to keep console
  # output tidy. Plymouth has already quit and the session logs to journald.
  systemd.services.greetd.serviceConfig.Type = lib.mkForce "exec";
  nix = {
    settings.experimental-features = [
      "nix-command"
      "flakes"
    ];
    gc = {
      automatic = true;
      dates = "weekly";
      options = "--delete-older-than 7d";
    };

    optimise.automatic = true;

    settings = {
      # Binary caches from shared config
      substituters = common.nix.substituters;
      trusted-public-keys = common.nix.trustedPublicKeys;
    };
  };

  networking = {
    hostName = "nixos"; # Define your hostname.
    extraHosts = builtins.readFile ./config/hosts/hosts;

    # Enable networking
    networkmanager = {
      enable = true;
      # Let a system-level dnsmasq handle DNS on 127.0.0.1
      dns = "default";
    };
    # Use local stub; dnsmasq forwards exclusively to the upstream resolver.
    nameservers = [ "127.0.0.1" ];
  };

  # Set your time zone.
  time.timeZone = "Europe/Prague";

  # Select internationalisation properties.
  i18n.defaultLocale = "en_US.UTF-8";

  # Trust mkcert CA
  security.pki.certificateFiles = [
    ./mkcert-ca.pem
  ];

  i18n.extraLocaleSettings = {
    LC_ADDRESS = "cs_CZ.UTF-8";
    LC_IDENTIFICATION = "cs_CZ.UTF-8";
    LC_MEASUREMENT = "cs_CZ.UTF-8";
    LC_MONETARY = "cs_CZ.UTF-8";
    LC_NAME = "cs_CZ.UTF-8";
    LC_NUMERIC = "cs_CZ.UTF-8";
    LC_PAPER = "cs_CZ.UTF-8";
    LC_TELEPHONE = "cs_CZ.UTF-8";
    LC_TIME = "cs_CZ.UTF-8";
  };

  services = {
    # Bonjour-compatible discovery for LAN devices and nixos.local.
    avahi = {
      enable = true;
      nssmdns4 = true;
      openFirewall = true;
      settings.publish = {
        disable-publishing = false;
        publish-addresses = true;
        publish-workstation = true;
      };
      # avahi 0.8 reads back the probes it sends, and it can send a queued
      # probe after the record it belongs to has been withdrawn. The copy then
      # matches nothing published here, counts as another host's claim, and
      # the daemon renames itself to nixos-2. Every boot withdraws one: the
      # link-local AAAA record gives way to the global address about 1.4 s
      # after link-up. Probing normally ends before that, but avahi's timers
      # follow the wall clock, so it runs longer whenever NTP steps the clock
      # back in between. The patch cancels the queued probe with its record.
      package = pkgs.avahi.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [ ./avahi-cancel-withdrawn-probe.patch ];
      });
      # OpenSSH is enabled below; advertise only that intentional service.
      extraServiceFiles.ssh = "${pkgs.avahi}/etc/avahi/services/ssh.service";
    };

    # Local caching resolver forwarding all queries to the upstream resolver
    dnsmasq = {
      enable = true;
      settings = {
        no-resolv = true;
        strict-order = true;
        bind-interfaces = true;
        listen-address = [
          "127.0.0.1"
          "::1"
        ];
        # Do not include resolvconf-provided auxiliary configs
        conf-file = lib.mkForce [ ];
        resolv-file = lib.mkForce [ ];
        # Forward exclusively to the upstream resolver
        server = lib.mkForce [ upstreamDns ];
        cache-size = 400;
      };
    };
    xserver = {
      # Enable the X11 windowing system.
      enable = true;

      # Configure keymap in X11
      xkb = {
        layout = "us";
        variant = "";
      };

      # Load "nvidia" driver for Xorg and Wayland
      videoDrivers = [ "nvidia" ];
    };

    gnome.gnome-keyring.enable = true;
    # Login: greetd autologin straight into Hyprland.
    greetd = {
      enable = true;
      settings = rec {
        initial_session = {
          # The launcher, not the bare Hyprland binary — same thing the
          # hyprland.desktop session file execs (Hyprland >= 0.55 warns
          # otherwise). HYPRLAND_CONFIG preserves the Home Manager symlink;
          # --config canonicalizes it and pins reloads to the login generation.
          # systemd-cat sends Hyprland's startup log to the journal; on the VT
          # it flashed a screen of text between the splash and the desktop.
          command = "${config.systemd.package}/bin/systemd-cat --identifier=hyprland env HYPRLAND_CONFIG=/home/${name}/.config/hypr/hyprland.lua start-hyprland";
          user = name;
        };
        # Also autologin after logout/session exit (no greeter on this box;
        # SDDM's autologin behaved the same at boot, greeter only on logout).
        default_session = initial_session;
      };
    };

    # Enable CUPS to print documents.
    printing.enable = true;

    # Enable sound with pipewire.
    pulseaudio.enable = false;
    pipewire = {
      enable = true;
      alsa.enable = true;
      alsa.support32Bit = true;
      pulse.enable = true;
      # If you want to use JACK applications, uncomment this
      #jack.enable = true;

      # use the example session manager (no others are packaged yet so this is enabled by default,
      # no need to redefine it in your config for now)
      #media-session.enable = true;
    };

    # Some programs need SUID wrappers, can be configured further or are
    # started in user sessions.
    # programs.mtr.enable = true;
    # programs.gnupg.agent = {
    #   enable = true;
    #   enableSSHSupport = true;
    # };

    # List services that you want to enable:

    # Enable the OpenSSH daemon with hardened settings
    openssh = {
      enable = true;
      settings = {
        PermitRootLogin = "no";
        PasswordAuthentication = false;
        KbdInteractiveAuthentication = false;
        X11Forwarding = false;
        # The Mac reverse-forwards its PulseAudio socket for OMP voice
        # (common.ompVoice). sshd never removes that socket file when the
        # session ends, so without unlink the next attach fails to bind.
        StreamLocalBindUnlink = true;
        # A sleeping Mac leaves the forwarded socket accepting connections
        # that never answer, which hangs any OMP recording that starts then.
        # Drop unresponsive clients after 60 s so the socket goes stale and
        # OMP falls back to local audio.
        ClientAliveInterval = 15;
        ClientAliveCountMax = 4;
      };
    };

    hardware.openrgb = {
      enable = true;
      package = pkgs.openrgb-with-all-plugins;
      motherboard = "amd";
      server = {
        port = 6742;
      };
    };

    # SMART health for the NVMe drives. A failing attribute raises a desktop
    # notification through systembus-notify; the xmessage path that
    # services.xserver.enable would switch on shows nothing under Wayland.
    smartd = {
      enable = true;
      notifications = {
        x11.enable = false;
        systembus-notify.enable = true;
      };
    };

    # Firmware inventory and LVFS updates (`fwupdmgr get-updates`). The EFI
    # capsule app is signed for Secure Boot by the lanzaboote module.
    fwupd.enable = true;

    # Disable systemd-resolved to prevent excessive cache flushes that
    # trigger application-level network change events.
    resolved.enable = lib.mkForce false;
  };
  xdg = {
    autostart = {
      enable = true;
    };
    portal = {
      enable = true;
    };
    terminal-exec = {
      settings = {
        default = [ "ghostty.desktop" ];
      };
    };
  };

  # Tom's passwordless sudo is limited to two allowlisted binaries. `systemctl` only
  # gets the service-lifecycle verbs below and a bare `reboot`; enable, mask,
  # edit, set-property and the rest still prompt. `nixos-rebuild` lets coding agents deploy this
  # repo without a password prompt (see AGENTS.md). That rule is
  # root-equivalent: `switch` activates whatever flake the caller names, as
  # root. `sw` stays on nh's normal elevation path: nh wraps activation in
  # `sudo env ... <cmd>`, so allowlisting it would mean allowlisting every
  # command.
  security.sudo.extraRules = [
    {
      users = [ name ];
      commands =
        map
          (verb: {
            command = "/run/current-system/sw/bin/systemctl ${verb} *";
            options = [ "NOPASSWD" ];
          })
          [
            "start"
            "stop"
            "restart"
            "reload"
            "try-restart"
            "reset-failed"
          ]
        ++ [
          # `systemctl reboot` goes through logind, which warns Herdr before
          # anything is killed, so Terka's Herdr server saves her tabs first.
          # Without this rule, agents rebooted over SSH with `systemctl start
          # reboot.target`, which skips logind. Herdr then saves only on SIGTERM,
          # which can reach it after her panes have died, and it saves each
          # dead pane as closed: on 10 December 2026 her next start restored
          # one empty tab in place of ten. `start *` still allows that form.
          {
            command = "/run/current-system/sw/bin/systemctl reboot";
            options = [ "NOPASSWD" ];
          }
          {
            command = "/run/current-system/sw/bin/nixos-rebuild";
            options = [ "NOPASSWD" ];
          }
        ];
    }
    # Terka gets unrestricted passwordless sudo on this host.
    {
      users = [ "terka" ];
      commands = [
        {
          command = "ALL";
          options = [ "NOPASSWD" ];
        }
      ];
    }
  ];
  security.rtkit.enable = true;

  # Enable touchpad support (enabled default in most desktopManager).
  # services.xserver.libinput.enable = true;

  # Define a user account. Don't forget to set a password with 'passwd'.
  users.users.${name} = {
    isNormalUser = true;
    description = fullName;
    extraGroups = [
      "networkmanager"
      "wheel"
      "docker"
      "video"
      "render"
      "gamemode"
    ];
    packages = [ ];
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFBlOVKsct1Qrd9uKbKr962p0Zv7m2TV5Ggdc+KltH2P moshi"
      # Authentik RAC "Tom Nix" endpoint (homelab-services, OpenBao
      # kv/apps/authentik-rac). Cluster pods reach this host from the Talos
      # node addresses; the key gets a shell and nothing else.
      ''from="10.11.0.10,10.11.0.11",restrict,pty ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJ0SHGcdPxfwth2Qe1IH4SSqubvjiQXFcDteiOBX8z5H authentik-rac@proxmox-lab''
    ];
  };

  # Terka's account. She uses this host over SSH from her MacBook and is an
  # admin here: passwordless sudo (see security.sudo.extraRules above) plus
  # docker, which is root-equivalent.
  users.users.terka = {
    isNormalUser = true;
    description = "Terka";
    extraGroups = [
      "networkmanager"
      "video"
      "render"
      "wheel"
      "docker"
    ];
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKmAUQKfH5oXfgIV1NdTtuv3ECMTruvS0x/8qxaksION terka@Terezas-MBP"
    ];
  };

  # Maaaybe make this home manager somehow someday
  # maybe make some proper config, inspire from lazyvim

  # Rename clobbered unmanaged files instead of failing activation (matches
  # darwin; ported from a hotfix found in the old /etc/nixos/home clone).
  home-manager.backupFileExtension = "hm-bak";

  # List packages installed in system profile. To search, run:
  # $ nix search wget
  environment.systemPackages = with pkgs; [
    v4l-utils
    ffmpeg-headless
    sbctl
    mangohud
    protonup-ng
    protontricks
    prusa-slicer
    goverlay
    docker-buildx
    docker-compose
    libva
    libva-utils
    nvidia-vaapi-driver
  ];

  # This value determines the NixOS release from which the default
  # settings for stateful data, like file locations and database versions
  # on your system were taken. It's perfectly fine and recommended to leave
  # this value at the release version of the first install of this system.
  # Before changing this value read the documentation for this option
  # (e.g. man configuration.nix or on https://nixos.org/nixos/options.html).
  system.stateVersion = "24.05";
  services.udev.extraRules = ''
    # Disable USB autosuspend for Logitech C920 webcam (prevents white/blank frames)
    ACTION=="add", SUBSYSTEM=="usb", ATTR{idVendor}=="046d", ATTR{idProduct}=="08e5", ATTR{power/autosuspend}="-1", ATTR{power/control}="on"
    # Stable name for the NVIDIA card that drives the desktop, for Hyprland's
    # AQ_DRM_DEVICES. cardN follows driver load order, so a hard-coded node
    # breaks Hyprland's start when that order changes.
    SUBSYSTEM=="drm", KERNEL=="card*", KERNELS=="0000:01:00.0", SYMLINK+="dri/nvidia-dgpu"
  '';
  # Grants the logged-in user hidraw access to the Arctis Pro Wireless base
  # (1038:1290), which the Quickshell bar's arctis helper queries.
  services.udev.packages = [ pkgs.headsetcontrol ];

  hardware = {
    # Paused while the HP printer is unreachable; CUPS keeps existing queues.
    printers = lib.mkIf false {
      ensurePrinters = [
        {
          name = "HP_Color_LaserJet_4302";
          description = "HP Color LaserJet Pro MFP 4302";
          location = "Home";
          deviceUri = "ipp://10.10.60.248/ipp/print";
          model = "everywhere";
        }
      ];
      ensureDefaultPrinter = "HP_Color_LaserJet_4302";
    };

    # Web Bluetooth in Chromium talks to the thermal label printer through BlueZ.
    bluetooth.enable = true;

    steam-hardware.enable = true;

    # Did you read the comment?

    # Enable graphics driver in NixOS unstable/NixOS 24.11
    graphics.enable = true;
    graphics.enable32Bit = true;
    graphics.extraPackages = with pkgs; [
      nvidia-vaapi-driver
      libva-vdpau-driver
      libvdpau-va-gl
    ];

    nvidia = {
      # Modesetting is required.
      modesetting.enable = true;

      # Nvidia power management. Experimental, and can cause sleep/suspend to fail.
      # Enable this if you have graphical corruption issues or application crashes after waking
      # up from sleep. This fixes it by saving the entire VRAM memory to /tmp/ instead
      # of just the bare essentials.
      powerManagement.enable = false;

      # Fine-grained power management. Turns off GPU when not in use.
      # Experimental and only works on modern Nvidia GPUs (Turing or newer).
      powerManagement.finegrained = false;

      # Use the NVidia open source kernel module (not to be confused with the
      # independent third-party "nouveau" open source driver).
      # Support is limited to the Turing and later architectures. Full list of
      # supported GPUs is at:
      # https://github.com/NVIDIA/open-gpu-kernel-modules#compatible-gpus
      # Only available from driver 515.43.04+
      # Currently "beta quality", so false is currently the recommended setting.
      open = false;

      # Enable the Nvidia settings menu,
      # accessible via `nvidia-settings`.
      nvidiaSettings = true;

      # New-feature branch (615+), not production (595): 615.71.09 fixed
      # VK_NV_low_latency2 (Reflex) not reducing latency on Wayland surfaces,
      # which native-Wayland CS2 uses. Revert to `production` if it regresses.
      package = config.boot.kernelPackages.nvidiaPackages.latest;
    };
  };

  boot.kernel.sysctl = {
    # Helps newer games/launchers that allocate many memory maps.
    "vm.max_map_count" = 2147483642;
  };

  virtualisation.docker = {
    enable = true;
    rootless = {
      enable = false;
      setSocketVariable = false;
    };
    daemon.settings = {
      # Ensure containers also use the same upstream resolver
      dns = lib.mkForce [ upstreamDns ];
      dns-opts = common.docker.dnsOpts;
      insecure-registries = common.docker.insecureRegistries;
      default-address-pools = common.docker.addressPools lib;
    };
  };

  # Docker publishes ports with its own NAT rules. Those packets are forwarded,
  # so they never reach the INPUT chain `networking.firewall` filters: a
  # compose file saying "5432:5432" was open to the whole LAN. DOCKER-USER is
  # the chain Docker leaves for the host's own policy. Only replies and traffic
  # that starts on a Docker bridge may enter a container network. Published
  # ports stay reachable from this machine itself, which is the OUTPUT path.
  # To expose one on purpose, RETURN it above the DROP rules.
  networking.firewall = {
    extraCommands = ''
      ip46tables -N DOCKER-USER 2> /dev/null || true
      ip46tables -F DOCKER-USER
      ip46tables -A DOCKER-USER -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
      ip46tables -A DOCKER-USER -i docker0 -j RETURN
      ip46tables -A DOCKER-USER -i br-+ -j RETURN
      ip46tables -A DOCKER-USER -o docker0 -j DROP
      ip46tables -A DOCKER-USER -o br-+ -j DROP
    '';
    extraStopCommands = ''
      ip46tables -F DOCKER-USER 2> /dev/null || true
    '';
  };
  programs = {
    evolution = {
      enable = true;
      plugins = [ pkgs.evolution-ews ];
    };
    steam = {
      enable = true;
      # Steam with the Millennium loader, which injects the skin from
      # modules/home/steam-theme (and any Millennium plugins) into the client.
      # The wrapper links its bootstrap over libXtst.so.6 in
      # ~/.local/share/Steam/ubuntu12_32 and ubuntu12_64 on every start; when
      # going back to plain `pkgs.steam`, delete those two links as well.
      package = pkgs.steamWithMillennium;
      gamescopeSession.enable = true;
      extraCompatPackages = [ pkgs.proton-ge-bin ];
    };
    gamescope = {
      enable = true;
      capSysNice = true;
    };
    gamemode.enable = true;
    # Moshi on the phone connects over public IPv6; this installs mosh-server
    # and opens UDP 60000-61000 on the host firewall.
    mosh.enable = true;
  };

  environment.sessionVariables = {
    STEAM_EXTRA_COMPAT_TOOLS_PATHS = "\${HOME}/.steam/root/compatibilitytools.d";
    LIBVA_DRIVER_NAME = "nvidia";
    VDPAU_DRIVER = "nvidia";
    NVD_BACKEND = "direct";
  };
}
