{
  config,
  lib,
  pkgs,
  ...
}:

let
  common = import ../../../lib/common { };
  nixosV6Address = "2a0d:3344:78f0:9f07:c8b8:5c45:e58e:b26e";
  # Yggdrasil overlay address of the same host, derived from its key in
  # secrets/yggdrasil/nixos-private.pem (`yggdrasil -useconf -address`).
  # Stable for as long as that key is.
  nixosYggAddress = "204:f4f4:6226:ebeb:780b:1c4a:847e:4bbc";
  # The Mac's overlay address, derived the same way from
  # secrets/yggdrasil/macos-private.pem.
  macosYggAddress = "200:4c70:83f0:269e:e54c:525e:5ebf:39de";

  # Personal and work hosts belong to Tom; other users keep only "*".
  isTom = config.home.username == common.user.name;

  # Single source of truth for SSH hosts. Blocks use upstream ssh_config
  # directive names; the attribute name becomes the `Host` pattern.
  # ~/.omp/agent/ssh.json is derived from this set below.
  sshSettings = {
    # Restore useful defaults for all hosts
    "*" = {
      AddKeysToAgent = "yes";
      Compression = true;
      ServerAliveInterval = 60;
      ServerAliveCountMax = 10;
      ControlMaster = "auto";
      ControlPath = "~/.ssh/sockets/%C";
      ControlPersist = "600";
    };
  }
  // lib.optionalAttrs isTom {
    # The homelab's Proxmox host, `beast`, on the storage VLAN. Its containers
    # are reached from it with `pct exec` (102 is the storage container).
    "proxmox" = {
      HostName = "10.10.50.2";
      User = "root";
    };

    # mDNS name published by the NixOS host's avahi; its DHCP address has
    # changed before, so no hardcoded IP.
    "nixos-desktop" = {
      HostName = "nixos.local";
      User = "tom";
    };

    # Global IPv6 address of the same host, reachable from outside the home
    # network without a VPN, but only when the client itself has IPv6.
    # The host-key alias keeps one known_hosts identity across all paths.
    "nixos-v6" = {
      HostName = nixosV6Address;
      User = "tom";
      AddressFamily = "inet6";
      HostKeyAlias = "nixos.local";
    };

    # Same host over Yggdrasil (modules/*/privacy-networks). The overlay runs
    # over IPv4 through public peers, so it works on networks that give the
    # Mac no IPv6, such as the phone hotspot. Never route this via wg0: that
    # tunnel is a company VPN.
    # Herdr's "nixos" machine on the Mac connects through this alias, in the
    # TUI and in the Herdr app.
    "nixos-ygg" = {
      HostName = nixosYggAddress;
      User = "tom";
      AddressFamily = "inet6";
      HostKeyAlias = "nixos.local";
    }
    // lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
      # OMP voice while Herdr on the Mac is connected (common.ompVoice): the
      # Mac's PulseAudio socket appears on NixOS where the omp wrapper looks
      # first. Every connection through this alias asks for the forward. The
      # Herdr TUI's bridge rides on a ControlMaster, so the persist window is
      # cut to 60 s: quitting the TUI hands voice back to NixOS within a
      # minute instead of ten. The Herdr app's herdr-core keeps a connection
      # of its own (ControlMaster=no) for as long as it runs, with or without
      # the app's window, so with the app voice stays on the Mac for as long
      # as that core is connected.
      RemoteForward = [
        {
          bind.address = common.ompVoice.nixosSocket;
          host.address = "${common.ompVoice.macRuntimeDir}/native";
        }
      ];
      ControlPersist = "60";
    };

    # The reverse of nixos-ygg: the Mac roams, and Yggdrasil is the one path
    # that reaches it on any network. Herdr's "macos" machine on NixOS, in the
    # Herdr app, connects through this alias; the Mac's sshd and the key it
    # accepts live in systems/aarch64-darwin/macos.
    "macos-ygg" = {
      HostName = macosYggAddress;
      User = "tom";
      AddressFamily = "inet6";
    };

    # The BMW's Raspberry Pi (car-display, horse-rally) over Yggdrasil, from any
    # network while the Pi has internet in the car. Its firewall (car-display's
    # dev/pi/ygg-guard.nft) lets SSH in from the Mac's Yggdrasil address only.
    # Both car aliases share one known_hosts identity, horse-rally.local.
    "car-pi" = {
      HostName = common.yggdrasil.addresses.car;
      User = "pi";
      AddressFamily = "inet6";
      HostKeyAlias = "horse-rally.local";
    };

    # The same Pi when cabled to the Mac's Internet Sharing: its mDNS name, as
    # its DHCP address there has changed between .2 and .3.
    "car-pi-lan" = {
      HostName = "horse-rally.local";
      User = "pi";
      HostKeyAlias = "horse-rally.local";
    };

    # Attach directly to the persistent NixOS tmux session.
    "nixos-session" = {
      HostName = "nixos.local";
      User = "tom";
      RequestTTY = "force";
      RemoteCommand = "mux main";
    };

    "lempls" = {
      HostName = "lempls.com";
      User = "puma";
    };

    # NOTE: the key must live at ~/.ssh/tom-mac.pem (mode 600) on the Mac —
    # it used to sit in ~/Downloads, which sync/cleanup tools can eat.
    "tom-server teplice-ec2" = {
      HostName = "ec2-35-159-178-203.eu-central-1.compute.amazonaws.com";
      User = "ec2-user";
      IdentityFile = "~/.ssh/tom-mac.pem";
      IdentitiesOnly = true;
    };

    "server-178" = {
      HostName = "178.22.117.90";
      User = "tom151";
      Port = 32479;
      ProxyJump = "tom-server";
    };

    "hexpol-camera internal-10-104-128-2" = {
      HostName = "10.104.128.2";
      User = "tom151";
      ProxyJump = "server-178";
    };

    "hexpol-camera-8080 internal-10-104-128-2-8080" = {
      HostName = "178.22.117.90";
      User = "tom151";
      Port = 32479;
      ProxyJump = "tom-server";
      LocalForward = [
        {
          bind = {
            address = "127.0.0.1";
            port = 8080;
          };
          host = {
            address = "10.104.128.2";
            port = 8080;
          };
        }
      ];
      ExitOnForwardFailure = true;
    };

    "gitlab-tom151" = {
      HostName = "gitlab.com";
      User = "git";
      IdentityFile = "~/.ssh/id_ed25519_gitlab_tom151";
      IdentitiesOnly = true;
      ControlMaster = "no";
      ControlPath = "none";
    };

    "hbc-server" = {
      HostName = "185.156.39.202";
      User = "tech1";
      Port = 33894;
    };
  }
  // lib.optionalAttrs (isTom && pkgs.stdenv.hostPlatform.isLinux) {
    # Terka's MacBook (systems/aarch64-darwin/terka), for Hermes' gate and
    # nothing else, hence not in OMP's registry below. Its key was made for this
    # one connection, exists only on this machine, and has no passphrase, since
    # the gate cannot type one. It lies beside the age keys because
    # desktop-backup leaves that folder out, unlike ~/.ssh.
    "terka-ygg" = {
      # A name that never resolves (RFC 2606) until the address is known.
      HostName =
        if common.yggdrasil.addresses.terka == null then
          "terka-ygg.invalid"
        else
          common.yggdrasil.addresses.terka;
      User = common.terkaMac.user;
      AddressFamily = "inet6";
      IdentityFile = "~/.config/sops/age/terka-relay_ed25519";
      IdentitiesOnly = true;
      # Neither offer the agent's keys there nor leave this one in the agent.
      IdentityAgent = "none";
      AddKeysToAgent = "no";
      HostKeyAlias = "terka-ygg";
      StrictHostKeyChecking = true;
      UserKnownHostsFile = "${pkgs.writeText "terka-ygg-known-hosts" (
        lib.optionalString (common.terkaMac.hostKey != null) "terka-ygg ${common.terkaMac.hostKey}\n"
      )}";
    };
  };

  # Blocks OMP's ssh:// registry should not expose: the pattern block, git
  # transport, the forced-RemoteCommand tmux session, the port-forward
  # profile (none of them serve plain shell/file access), and Terka's Mac.
  ompExcludedHosts = [
    "*"
    "gitlab-tom151"
    "nixos-session"
    "hexpol-camera-8080 internal-10-104-128-2-8080"
    "terka-ygg"
  ];

  # OMP host registry entries: name + description only. Connection details
  # stay in ssh_config — `host` points back at the alias, so OpenSSH still
  # resolves user, port, keys, and jump chains from the blocks above.
  ompSshHosts = lib.mapAttrs' (
    pattern: block:
    let
      alias = lib.head (lib.splitString " " pattern);
    in
    lib.nameValuePair alias {
      host = alias;
      description =
        "${block.User}@${block.HostName}"
        + lib.optionalString (block ? Port) ":${toString block.Port}"
        + lib.optionalString (block ? ProxyJump) " via ${block.ProxyJump}";
    }
  ) (builtins.removeAttrs sshSettings ompExcludedHosts);
in
{
  programs.ssh = {
    enable = true;

    # Suppress deprecation warning about default values
    enableDefaultConfig = false;

    settings = sshSettings;

    extraConfig = ''
      Include ~/.orbstack/ssh/config
    '';
  };

  home.file.".ssh/sockets/.keep" = {
    text = "";
  };

  # OMP ssh:// host registry, derived from sshSettings. Read-only store
  # symlink: `omp ssh add --scope user` cannot write it — add hosts here.
  home.file.".omp/agent/ssh.json" = lib.mkIf isTom {
    text = builtins.toJSON { hosts = ompSshHosts; };
  };
}
