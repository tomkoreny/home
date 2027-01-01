# Terka's MacBook, as far as Hermes needs it: `--on terka` of the gate
# (modules/nixos/hermes-herdr-gate) asks Tern here, over ssh and Yggdrasil.
#
# It is her Mac. This host holds Tern, OMP, Yggdrasil, sshd for one key and its
# own upgrades, and nothing else: no Home Manager, no Homebrew, no macOS
# defaults, no shell or dotfiles, and nothing out of Tom's profile. So
# flake.nix gives it single modules instead of all of modules/darwin.
#
# She installs it with scripts/setup-terka-mac.sh. Afterwards its address and
# ssh host key go into lib/common, and the desktop can reach it.
{
  inputs,
  lib,
  pkgs,
  ...
}:
let
  common = import ../../../lib/common { };
  inherit (common.terkaMac) user relayPublicKey;
  desktop = common.yggdrasil.addresses.nixos;

  tern = pkgs.callPackage ../../../modules/home/tern/package.nix { };
  # Not the build of modules/home/packages/omp.nix, which is in no cache and
  # takes 9 GB of memory to compile. The release, prebuilt by numtide.
  omp = inputs.nix-ai-tools.packages.${pkgs.stdenv.hostPlatform.system}.omp;

  # Keeps Tern's session daemon running from her login on. Hermes' gate may not
  # start Tern, and the daemon ends by itself 10 seconds after the last window
  # closed when no program runs in it, a minute after its start when nobody
  # came (Tern 1.0.8, daemon/server.rs). A client that stays connected holds
  # it; `tern events` is one and does nothing else. This needs no remote
  # service (modules/darwin/tern-remote), so none runs: that one would also
  # admit every key in ~/.ssh/authorized_keys to a shell and listen for
  # clients through Stencil's relay and on UDP 8376.
  #
  # `daemon --login` is what Tern's own Start at login runs: it starts the
  # daemon as Tern itself does, unless one answers.
  ternSessions = pkgs.writeShellScript "tern-sessions" ''
    # Tern's note that its user chose Stop Sessions.
    held="$HOME/Library/Application Support/Tern/held"
    while :; do
      # The profile's link, looked up each time, so an upgrade is taken up.
      tern=$(/usr/bin/readlink -f /etc/profiles/per-user/${user}/bin/tern)
      "$tern" daemon --login
      tries=0
      until "$tern" inspect --json > /dev/null 2>&1; do
        tries=$((tries + 1))
        [ "$tries" -lt 30 ] || exit 1
        /bin/sleep 1
      done
      "$tern" events --filter bell > /dev/null 2>&1
      # Her stop holds until she opens Tern or logs in again.
      [ ! -e "$held" ] || exit 0
      /bin/sleep 5
    done
  '';
in
{
  tomkoreny.darwin = {
    privacy-networks = {
      enable = true;
      i2p = false;
      ownIdentity = true;
      # The homelab gateway admits only the keys it knows.
      yggdrasilPeers = common.yggdrasil.publicPeers;
      # No announcements and no listener on the networks she joins.
      yggdrasilSettings.MulticastInterfaces = [ ];
      # The mesh is public and she runs development servers. Yggdrasil hands
      # over only packets whose source is the sender's own address, and all
      # of those are in 200::/7, so these two rules see everything that comes
      # in from it: ssh from the desktop, and nothing else, not even a ping.
      firewallRules = ''
        pass in quick inet6 proto tcp from ${desktop} to any port 22 flags any keep state
        block drop in quick inet6 from 200::/7 to any
      '';
      requireFirewall = true;
    };
    system-upgrade = {
      enable = true;
      host = "terka";
      downloadOnly = omp;
    };
    # Upgrades leave old generations behind.
    nix-gc.enable = true;
  };

  system.primaryUser = user;
  # Not in users.knownUsers: nix-darwin neither creates nor changes the account.
  users.users.${user} = {
    home = "/Users/${user}";
    packages = [
      tern
      omp
    ];
    # The gate's key and no other (modules/home/ssh), and only from the
    # desktop. `restrict`: commands, but no terminal and no forwarding.
    openssh.authorizedKeys.keys = [ ''from="${desktop}",restrict ${relayPublicKey}'' ];
  };

  # launchd's sshd listens on every interface. Before macOS's own settings,
  # because sshd keeps the first value it reads. What is in
  # ~/.ssh/authorized_keys stays there and opens nothing.
  services.openssh = {
    enable = true;
    prependConfig = ''
      PermitRootLogin no
      PasswordAuthentication no
      KbdInteractiveAuthentication no
      AuthorizedKeysFile none
    '';
  };

  launchd.user.agents.tern-sessions = {
    command = "${ternSessions}";
    serviceConfig = {
      RunAtLoad = true;
      KeepAlive.SuccessfulExit = false;
      # The daemon outlives this agent, as it does Tern's own.
      AbandonProcessGroup = true;
      ProcessType = "Interactive";
    };
  };

  # Determinate manages the Nix daemon and /etc/nix/nix.conf.
  nix.enable = false;

  # What nix-darwin would otherwise set up by default: shells, sudo, the ssh
  # client, certificates, terminfo, manuals and /Applications/Nix Apps.
  programs = {
    bash.enable = false;
    zsh.enable = false;
    man.enable = false;
    info.enable = false;
  };
  documentation.enable = false;
  security = {
    pam.services.sudo_local.enable = false;
    pki.installCACerts = false;
    sudo.keepTerminfo = false;
  };
  environment.etc = {
    "ssh/ssh_config.d/100-nix-darwin.conf".enable = false;
    terminfo.enable = false;
  };
  system.activationScripts.applications.text = lib.mkForce "";

  # No system.configurationRevision: with it every commit would be a new
  # system. /var/db/system-upgrade/revision has the commit.
  nixpkgs.hostPlatform = "aarch64-darwin";
  system.stateVersion = 6;
}
