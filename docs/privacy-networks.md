# I2P and Yggdrasil

Both hosts run:

- **i2pd**, with its web console and local HTTP/SOCKS proxies bound only to
  loopback.
- **Yggdrasil**, with a distinct Ed25519 identity per host. The private keys are
  encrypted under `secrets/yggdrasil/` and decrypted by sops-nix.

Terka's MacBook runs Yggdrasil alone. It makes its own key at its first
activation and keeps it in `/var/db/yggdrasil`. Yggdrasil starts there only
once pf lets in nothing from the mesh but the NixOS desktop's ssh
(`requireFirewall`); when it does not start, `/var/log/yggdrasil.log` says why.

The configured public Yggdrasil peers are community-operated. Check the current
list at <https://publicpeers.neilalexander.dev/> if either peer stops working.
Override `yggdrasilPeers` in the relevant host configuration to replace them:

```nix
tomkoreny.nixos.privacy-networks.yggdrasilPeers = [
  "tls://peer.example:12345"
];

# Use tomkoreny.darwin.privacy-networks.yggdrasilPeers on macOS.
```

## Deploy

Commit the new modules and encrypted secrets before deploying from a Git flake;
untracked files are excluded from `.#host` evaluations.

On NixOS:

```console
sudo nixos-rebuild switch --flake .#nixos
```

On macOS:

```console
darwin-rebuild switch --flake .#macos
```

The first I2P bootstrap can take several minutes while i2pd reseeds and builds
its network view.

## Use I2P

Open the local i2pd console:

- <http://127.0.0.1:7070/>

Configure an application with either local proxy:

- HTTP proxy: `127.0.0.1:4444`
- SOCKS proxy: `127.0.0.1:4447`

For command-line SOCKS clients, use `socks5h` rather than `socks5` so hostname
resolution also goes through i2pd:

```console
curl --proxy http://127.0.0.1:4444 http://i2pd.i2p/
curl --proxy socks5h://127.0.0.1:4447 http://i2pd.i2p/
```

Do not configure these proxies as public listeners. They intentionally bind to
localhost only.

## Use Yggdrasil

Inspect this node and its direct peers.

On NixOS:

```console
sudo yggdrasilctl -endpoint=unix:///run/yggdrasil/yggdrasil.sock getSelf
sudo yggdrasilctl -endpoint=unix:///run/yggdrasil/yggdrasil.sock getPeers
```

On macOS:

```console
sudo yggdrasilctl -endpoint=unix:///var/run/yggdrasil.sock getSelf
sudo yggdrasilctl -endpoint=unix:///var/run/yggdrasil.sock getPeers
```

`getSelf` reports the stable `200::/7` Yggdrasil address. Use that IPv6 address
to connect between the two hosts or to other Yggdrasil nodes. Host services must
still listen on IPv6, and the local firewall must permit their ports.

On macOS, waking the Mac or changing networks triggers a retry for disconnected
peers as soon as the network is ready. A second check eight seconds later covers
connections still timing out. Healthy connections stay open, and offline peers
keep their normal retry schedule between network changes.

## Service status and logs

NixOS:

```console
systemctl status i2pd yggdrasil
journalctl -u i2pd -u yggdrasil -f
```

macOS:

```console
launchctl print gui/$(id -u)/org.nixos.i2pd
sudo launchctl print system/org.nixos.yggdrasil
sudo launchctl print system/org.nixos.yggdrasil-reconnect
tail -f ~/Library/Logs/i2pd.log
sudo tail -f /var/log/yggdrasil.log
sudo tail -f /var/log/yggdrasil-reconnect.log  # errors only
```

The macOS i2pd state is stored in
`~/Library/Application Support/i2pd`. NixOS stores it in `/var/lib/i2pd`.

## Home tunnel (macOS)

`tomkoreny.darwin.home-tunnel` uses WireGuard through Yggdrasil. On IPv4-only
Wi-Fi the Mac reaches home through public Yggdrasil peers. With IPv6 it can
also dial `ygg.tomkoreny.com` directly. The Mac and gateway share an extra
random key. Rotate `secrets/wireguard/macos-home.psk` and the matching peer
in the homelab gateway Secret together.

Away from home, `home-tunnel-failover` sends internet traffic for both
families and DNS through home. More-specific local routes, work VPNs and
the Yggdrasil connections stay separate. This is not a kill switch: the
Mac uses the local network until the tunnel passes both probes and switches
back to local access if either probe fails, including for hotel logins.

The home router's link-local IPv6 address (`homeRouter`) identifies home
without asking for Wi-Fi location access. This is a routing hint, not proof
of network identity. At home the Mac normally stays on the local network.
The daemon checks both physical connections every five seconds. After two
failures with the other family working, it checks the tunnel before switching.
Three successful physical checks restore the local path.

- On IPv4-only networks, public IPv6 (`2000::/3`) goes home. So does
  `10.11.0.20`, the private address returned for `*.home.tomkoreny.com`
  by resolvers that only supply IPv4. Other IPv4 traffic stays local.
- On IPv6-only networks, `0.0.0.0/1` and `128.0.0.0/1` go home. VPN server
  routes follow IPv4 and `restartOnSwitch` services reconnect.
- Both modes keep Yggdrasil's own connections outside the tunnel.

Check the log and test either family without switching Wi-Fi. Binding a
request to the tunnel uses its interface-specific routes even on standby.

```console
tail -f /var/log/home-tunnel-failover.log
tun=$(sudo cat /var/run/wireguard/home.name)
sudo wg show "$tun"
curl -4 --interface "$tun" https://api.ipify.org
curl -6 --interface "$tun" https://api6.ipify.org
cat /var/run/home-tunnel-failover.*.state   # one per overridden family
scutil --dns | head -15                     # home resolver when fully tunneled
```

## Rotate a Yggdrasil identity

Each host must have its own private key. Never reuse one key on simultaneously
running nodes, and never commit an unencrypted PEM file.

To rotate a key, generate an Ed25519 key in a protected temporary location,
encrypt it with the repository's `.sops.yaml` recipients, replace only the
matching host file, and rebuild that host. Rotation changes its Yggdrasil IPv6
address.
