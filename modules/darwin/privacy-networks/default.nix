{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.tomkoreny.darwin.privacy-networks;
  common = import ../../../lib/common { };
  homeDir = common.user.homeDir { isDarwin = true; };

  secretName = "yggdrasil-private-key";
  # An own identity is made on this Mac (see the activation script below).
  secretPath =
    if cfg.ownIdentity then "/var/db/yggdrasil/private-key.pem" else "/etc/yggdrasil-private-key.pem";

  i2pdDataDir = "${homeDir}/Library/Application Support/i2pd";
  i2pdConfig = pkgs.writeText "i2pd.conf" ''
    daemon = false
    ipv4 = true
    ipv6 = true
    nat = true
    log = stdout
    # The default level, warn, is transport chatter: 215 MB of it in
    # ~/Library/Logs/i2pd.log by November 2026.
    loglevel = error

    [http]
    enabled = true
    address = 127.0.0.1
    port = 7070

    [httpproxy]
    enabled = true
    address = 127.0.0.1
    port = 4444

    [socksproxy]
    enabled = true
    address = 127.0.0.1
    port = 4447
  '';
  i2pdStart = pkgs.writeShellScript "start-i2pd" ''
    set -euo pipefail
    mkdir -p ${lib.escapeShellArg i2pdDataDir}
    exec ${lib.getExe pkgs.i2pd} \
      --datadir=${lib.escapeShellArg i2pdDataDir} \
      --conf=${i2pdConfig}
  '';

  yggdrasilConfig = pkgs.writeText "yggdrasil.conf" (
    builtins.toJSON (
      {
        AdminListen = "unix:///var/run/yggdrasil.sock";
        Peers = cfg.yggdrasilPeers;
        PrivateKeyPath = secretPath;
        NodeInfoPrivacy = true;
      }
      // cfg.yggdrasilSettings
    )
  );

  reconnectLog = "/var/log/yggdrasil-reconnect.log";
  watchNetwork = pkgs.runCommandCC "watch-network" { } ''
    $CC -O2 -Wall -fblocks -framework Network -framework IOKit ${./watch-network.c} -o "$out"
  '';
  reconnect = pkgs.writeShellScript "yggdrasil-reconnect" ''
    set -euo pipefail
    config=$1
    jq=${lib.getExe pkgs.jq}
    endpoint=$("$jq" -er .AdminListen "$config")
    ctl() {
      ${lib.getExe' pkgs.coreutils "timeout"} 5 \
        ${lib.getExe' pkgs.yggdrasil "yggdrasilctl"} -endpoint="$endpoint" "$@"
    }

    ${watchNetwork} | while read -r event; do
      if ! status=$(ctl -json getPeers); then
        echo "Cannot read Yggdrasil peers: $status" >&2
        continue
      fi

      # getPeers omits query parameters. Match by the bare URI but always
      # dial with the configured key pins and other options intact.
      "$jq" -r --slurpfile config "$config" '
        [.peers[] | select(.up == false and .inbound == false) | .remote] as $down
        | $config[0].Peers[] | select(split("?")[0] | IN($down[]))
      ' <<< "$status" | while IFS= read -r peer; do
        # In Yggdrasil 0.5.15 addPeer wakes the existing retry timer before
        # returning this error. Removing the peer first would drop live links.
        if ! result=$(ctl addPeer "uri=$peer") &&
           [[ "$result" != "Admin socket returned an error: peer is already configured" ]]; then
          echo "Cannot retry ''${peer%%\?*}: $result" >&2
        fi
      done
    done
  '';

  # Yggdrasil is a public mesh: any node on it can route to this Mac's
  # address. Nothing filtered that path, so every listener here (Screen
  # Sharing, AirPlay, a container's published port) answered from the mesh,
  # as a probe from NixOS showed on 2026-11-14. These pf rules admit what this
  # Mac starts itself and, from the mesh, only the NixOS desktop (its ssh, for
  # Herdr and administration, and its ping) and the home gateway's WireGuard
  # answers, which carry the fallback tunnel (modules/darwin/home-tunnel).
  # The Mac starts that tunnel too, so the first rule already covers it; the
  # explicit rule keeps it working should the state for it ever lapse.
  #
  # `flags any` lets connections that are already open when the rules load
  # carry on, the ssh session that deploys them included.
  defaultFirewallRules = ''
    pass out quick inet6 from any to 200::/7 flags any keep state
    pass in quick inet6 proto tcp from ${common.yggdrasil.addresses.nixos} to any port 22 flags any keep state
    pass in quick inet6 proto icmp6 from ${common.yggdrasil.addresses.nixos} to any icmp6-type echoreq keep state
    pass in quick inet6 proto udp from ${common.homeGateway.yggdrasil.address} port ${toString common.homeGateway.wireguard.port} to any keep state
    block drop in quick inet6 from 200::/7 to any
  '';
  firewallRules = pkgs.writeText "yggdrasil-firewall.pf" cfg.firewallRules;
  # macOS's /etc/pf.conf evaluates the anchors under com.apple and nothing
  # else, and a system update restores that file, so the rules go into an
  # anchor of their own under that name instead of into the file.
  firewallAnchor = "com.apple/300.Yggdrasil";
  # For trying changed rules without locking the NixOS desktop out, which is
  # the only way in while the Mac is away: create this file, deploy, test from
  # NixOS, then delete it. While it exists, freshly loaded rules are dropped
  # again after five minutes.
  firewallTrial = "${homeDir}/.local/state/yggdrasil-firewall/trial";
  firewall = pkgs.writeShellScript "yggdrasil-firewall" ''
    set -u
    say() { echo "$(/bin/date '+%F %T') $*"; }
    # pf filters nothing until it is enabled; a second -E only adds a reference.
    /sbin/pfctl -E >/dev/null 2>&1
    if ! output=$(/sbin/pfctl -q -a ${firewallAnchor} -f ${firewallRules} 2>&1); then
      say "loading ${firewallRules} failed: $output"
      exit 1
    fi
    if [ -e ${lib.escapeShellArg firewallTrial} ]; then
      say "trial: rules loaded, dropped again in 300 s unless ${firewallTrial} is removed"
      /bin/sleep 300
      if [ -e ${lib.escapeShellArg firewallTrial} ]; then
        /sbin/pfctl -q -a ${firewallAnchor} -F rules
        say "trial not confirmed: rules dropped"
      else
        say "trial confirmed: rules stay"
      fi
    fi
  '';

  # For requireFirewall: load the rules and succeed only when pf says that it
  # filters by them. Three things have to hold for that: pf is on, its main
  # rules evaluate the anchors under com.apple, and the anchor ends in the
  # block. At boot this fails until macOS has loaded /etc/pf.conf.
  ensureFirewall = pkgs.writeShellScript "yggdrasil-ensure-firewall" ''
    set -u
    refuse() { echo "$(/bin/date '+%F %T') no packet filter, no Yggdrasil: $*" >&2; exit 1; }
    enabled() { /sbin/pfctl -s info 2>/dev/null | /usr/bin/grep -q '^Status: Enabled'; }
    # Every -E adds a reference that stays, so only when it is needed.
    enabled || /sbin/pfctl -E >/dev/null 2>&1
    enabled || refuse "pf cannot be enabled"
    output=$(/sbin/pfctl -q -a ${firewallAnchor} -f ${firewallRules} 2>&1) ||
      refuse "loading ${firewallRules} failed: $output"
    /sbin/pfctl -s rules 2>/dev/null | /usr/bin/grep -q '^anchor "com\.apple/\*"' ||
      refuse "pf's main rules leave out the com.apple anchors"
    /sbin/pfctl -a ${firewallAnchor} -s rules 2>/dev/null |
      /usr/bin/grep -qxF 'block drop in quick inet6 from 200::/7 to any' ||
      refuse "${firewallAnchor} does not hold the block rule"
  '';
  yggdrasilBehindFirewall = pkgs.writeShellScript "yggdrasil-behind-firewall" ''
    ${ensureFirewall} || exit 1
    exec ${lib.getExe pkgs.yggdrasil} -useconffile ${yggdrasilConfig}
  '';
  # Yggdrasil told to stop ends in good order, and launchd leaves such a job
  # down. So once the rules are back this starts it; one that runs, runs on.
  ensureFirewallOrStop = pkgs.writeShellScript "yggdrasil-firewall-or-stop" ''
    job=system/${config.launchd.labelPrefix}.yggdrasil
    if ${ensureFirewall}; then
      /bin/launchctl kickstart "$job" >/dev/null 2>&1
      exit 0
    fi
    /bin/launchctl kill SIGTERM "$job"
    exit 1
  '';
in
{
  options.tomkoreny.darwin.privacy-networks = {
    enable = lib.mkEnableOption "I2P and Yggdrasil overlay networks";

    yggdrasilPeers = lib.mkOption {
      type = with lib.types; listOf str;
      default = common.yggdrasil.peers;
      description = "Outbound Yggdrasil peer URIs";
    };

    # The defaults of the options below are Tom's Mac.
    i2p = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Whether to run i2pd and its local proxies beside Yggdrasil";
    };

    ownIdentity = lib.mkEnableOption "an Yggdrasil key that this Mac makes at its first activation and keeps on its own disk, in place of the one under secrets/";

    yggdrasilSettings = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = { };
      description = "Settings to add to Yggdrasil's configuration";
    };

    firewallRules = lib.mkOption {
      type = lib.types.lines;
      default = defaultFirewallRules;
      defaultText = lib.literalMD "the NixOS desktop's ssh and ping, the home tunnel, and what this Mac starts itself";
      description = "pf rules for the traffic between this Mac and the Yggdrasil mesh";
    };

    requireFirewall = lib.mkEnableOption "Yggdrasil only behind its pf rules: it starts once they are in force, they are checked every minute, and it is stopped when they cannot be put back";
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = lib.optional cfg.i2p pkgs.i2pd ++ [ pkgs.yggdrasil ];

    launchd.user.agents.i2pd = lib.mkIf cfg.i2p {
      command = "${i2pdStart}";
      serviceConfig = {
        KeepAlive = {
          NetworkState = true;
          SuccessfulExit = false;
        };
        ProcessType = "Background";
        RunAtLoad = true;
        StandardOutPath = "${homeDir}/Library/Logs/i2pd.log";
        StandardErrorPath = "${homeDir}/Library/Logs/i2pd.log";
      };
    };

    sops.secrets.${secretName} = lib.mkIf (!cfg.ownIdentity) {
      sopsFile = ../../../secrets/yggdrasil/macos-private.pem;
      format = "binary";
      owner = "root";
      group = "wheel";
      mode = "0400";
      path = secretPath;
    };

    # Runs before the daemons are loaded. A key that is there is never
    # replaced, because the address follows from it. It goes from one program
    # to the other and into the file, not into the output or a command line.
    system.activationScripts.extraActivation.text = lib.mkIf cfg.ownIdentity ''
      if [ ! -s ${secretPath} ]; then
        echo "creating this Mac's Yggdrasil key..." >&2
        /usr/bin/install -d -m 0700 -o root -g wheel "$(dirname ${secretPath})"
        (
          umask 077
          ${lib.getExe pkgs.yggdrasil} -genconf | ${lib.getExe pkgs.yggdrasil} -useconf -exportkey > ${secretPath}.new
        )
        mv ${secretPath}.new ${secretPath}
      fi
    '';

    launchd.daemons.yggdrasil = {
      command =
        if cfg.requireFirewall then
          "${yggdrasilBehindFirewall}"
        else
          "${lib.getExe pkgs.yggdrasil} -useconffile ${yggdrasilConfig}";
      serviceConfig = {
        KeepAlive = {
          NetworkState = true;
          SuccessfulExit = false;
        };
        ProcessType = "Background";
        RunAtLoad = true;
        StandardOutPath = "/var/log/yggdrasil.log";
        StandardErrorPath = "/var/log/yggdrasil.log";
      };
    };

    # launchd opens stderr as the job user, which cannot create files in /var/log.
    system.activationScripts.launchd.text = lib.mkBefore ''
      if [ ! -e ${reconnectLog} ]; then
        /usr/bin/install -m 0640 -o daemon -g daemon /dev/null ${reconnectLog}
      fi
    '';

    launchd.daemons.yggdrasil-reconnect = {
      command = "${reconnect} ${yggdrasilConfig}";
      serviceConfig = {
        # The admin socket is root:daemon, mode 0660. No private key needed.
        UserName = "daemon";
        RunAtLoad = true;
        KeepAlive = true;
        StandardErrorPath = reconnectLog;
      };
    };

    launchd.daemons.yggdrasil-firewall = {
      command = if cfg.requireFirewall then "${ensureFirewallOrStop}" else "${firewall}";
      serviceConfig = {
        RunAtLoad = true;
        # pf keeps loaded rules until a reboot or until something flushes
        # them, and other software on this Mac drives pf as well (VPN
        # clients, Internet Sharing). Loading the same rules again is a
        # no-op, so do it every quarter of an hour. Calendar slots, because
        # macOS 27 parks StartInterval jobs (see modules/darwin/auto-upgrade).
        StartCalendarInterval =
          if cfg.requireFirewall then
            [ { } ] # every minute
          else
            map (minute: { Minute = minute; }) [
              0
              15
              30
              45
            ];
        # Written only when loading fails or a trial runs.
        StandardOutPath = "/var/log/yggdrasil-firewall.log";
        StandardErrorPath = "/var/log/yggdrasil-firewall.log";
      };
    };
  };
}
