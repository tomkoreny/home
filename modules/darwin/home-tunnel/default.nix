{
  config,
  lib,
  pkgs,
  ...
}:
# Borrow a missing IP family from home over the working one. WireGuard's
# endpoint is inside Yggdrasil, not the gateway's public IPv6 address.
#
# Key handling and the daemon overrides (KeepAlive, waiting for the Nix store)
# follow modules/darwin/wireguard; its comments explain them.
let
  cfg = config.tomkoreny.darwin.home-tunnel;
  common = import ../../../lib/common { inherit lib; };
  gw = common.homeGateway;
  interface = "home";
  secretName = "wireguard-home-private-key";
  secretPath = "/etc/wireguard-${interface}.key";

  # Pin the outer connections outside the tunnel, including AAAA-only peers.
  peerHosts = lib.concatMap (
    uri:
    let
      parsed = builtins.match "[a-z]+://([^/?]+):[0-9]+.*" uri;
    in
    lib.optional (parsed != null) (lib.removeSuffix "]" (lib.removePrefix "[" (builtins.head parsed)))
  ) config.tomkoreny.darwin.privacy-networks.yggdrasilPeers;

  failover = pkgs.writeShellScript "home-tunnel-failover" ''
    WG_INTERFACE=${lib.escapeShellArg interface}
    INGRESS=${lib.escapeShellArg gw.ingress}
    PEER_HOSTS=(${lib.escapeShellArgs (lib.unique peerHosts)})
    RESTART_LABELS=(${lib.escapeShellArgs cfg.restartOnSwitch})
    TIMEOUT=${lib.getExe' pkgs.coreutils "timeout"}
    ${builtins.readFile ./failover.sh}
  '';
in
{
  options.tomkoreny.darwin.home-tunnel = {
    enable = lib.mkEnableOption "IPv4 and IPv6 failover through the home WireGuard-over-Yggdrasil gateway";

    restartOnSwitch = lib.mkOption {
      type = with lib.types; listOf str;
      default = [ ];
      example = [ "org.nixos.strongswan" ];
      description = ''
        Labels of system launchd daemons to restart (`launchctl kickstart -k
        system/<label>`) whenever IPv4 moves into or out of the tunnel, for
        services that route through whatever path was current when they
        started.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    sops.secrets.${secretName} = {
      sopsFile = ../../../secrets/wireguard/macos-home-private.key;
      format = "binary";
      owner = "root";
      group = "wheel";
      mode = "0400";
      path = secretPath;
    };

    networking.wg-quick.interfaces.${interface} = {
      address = gw.wireguard.addresses.macos;
      # Fixed rather than derived from the physical uplink, as wg-quick would:
      # the encrypted packets go into Yggdrasil, not onto that link.
      mtu = 1420;
      # Only explicitly interface-bound clients can use the standby tunnel.
      # The daemon adds unscoped routes only for the missing family.
      table = "off";
      postUp = ''
        tun=$(/bin/cat /var/run/wireguard/${interface}.name)
        /sbin/route -n add -inet -ifscope "$tun" 0.0.0.0/1 -interface "$tun"
        /sbin/route -n add -inet -ifscope "$tun" 128.0.0.0/1 -interface "$tun"
        /sbin/route -n add -inet6 -ifscope "$tun" 2000::/3 -interface "$tun"
      '';
      privateKeyFile = secretPath;
      autostart = true;
      # No listenPort: wg0 already holds 51820 here, and this side always
      # initiates.

      peers = [
        {
          inherit (gw.wireguard) publicKey endpoint;
          allowedIPs = [
            "0.0.0.0/0"
            "::/0"
          ];
          # Keep the handshake warm even when both families work locally.
          persistentKeepalive = 25;
        }
      ];
    };

    launchd.daemons."wg-quick-${interface}".serviceConfig = {
      KeepAlive = lib.mkForce true;
      ThrottleInterval = 10;
      ProgramArguments = lib.mkForce [
        "/bin/sh"
        "-c"
        # Include the generated config path so launchd reloads the interface
        # when addresses or allowed prefixes change, not just on wg upgrades.
        "/bin/wait4path ${
          config.environment.etc."wireguard/${interface}.conf".source
        } && exec ${pkgs.wireguard-tools}/bin/wg-quick up ${interface}"
      ];
    };

    launchd.daemons.home-tunnel-failover = {
      command = "${failover}";
      serviceConfig = {
        RunAtLoad = true;
        KeepAlive = true;
        # Stopping removes its routes and restarts the restartOnSwitch daemons
        # gracefully, which waits up to 20 s each; launchd's default 20 s would cut that short.
        ExitTimeOut = 45;
        StandardOutPath = "/var/log/home-tunnel-failover.log";
        StandardErrorPath = "/var/log/home-tunnel-failover.log";
      };
    };
  };
}
