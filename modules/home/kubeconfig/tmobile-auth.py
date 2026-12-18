#!/usr/bin/env python3
"""Enroll Rancher ingress pins once, then provide short-lived kubectl credentials."""

import argparse
import base64
import fcntl
import hashlib
import http.client
import json
import os
from pathlib import Path
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timezone
from getpass import getpass
from urllib.parse import urlsplit
from uuid import UUID

BW = "@bw@"
VAULT_ORIGIN = "https://vault.home.tomkoreny.com"
VAULT_PROFILE = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "tmobile-auth/bitwarden"
KUBECTL = "@kubectl@"
KUBE = Path.home() / ".kube"
PINS = KUBE / "tmobile-certs"
CACHE = Path(os.environ.get("XDG_RUNTIME_DIR") or Path.home() / ".cache") / "tmobile-auth"
HOSTS = {"test": "test-rancher.acho.loc", "prod": "rancher.acho.loc"}
NAMESPACES = {"test": "xcarol-beta", "prod": "xcarol-prod"}
CLUSTER = "/k8s/clusters/local"
TLS_NAME = "ingress.local"
API = "client.authentication.k8s.io/v1"
DAY = 86400


class AuthError(Exception):
    pass


def atomic_write(path, data):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete_on_close=False) as tmp:
        tmp.write(data)
        tmp.close()
        os.replace(tmp.name, path)


def server(tier):
    return f"https://{HOSTS[tier]}{CLUSTER}"


def pin_file(tier):
    return PINS / f"{tier}.pem"


def enroll(tier):
    # The three ingress replicas have different self-signed leaf certificates.
    # Discovery sends no HTTP request, login, cookie or client certificate.
    host = HOSTS[tier]
    discovery = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    discovery.check_hostname = False
    discovery.verify_mode = ssl.CERT_NONE
    certs = {}
    for _ in range(9):
        with socket.create_connection((host, 443), timeout=6) as sock:
            with discovery.wrap_socket(sock, server_hostname=TLS_NAME) as tls:
                leaf = tls.getpeercert(binary_form=True)
                certs[hashlib.sha256(leaf).hexdigest()] = ssl.DER_cert_to_PEM_cert(leaf)
        if len(certs) == 3:
            break
    if len(certs) != 3:
        raise AuthError(f"{tier}: could not collect all three ingress certificates; pins unchanged.")
    pem = ''.join(certs[k] for k in sorted(certs)).encode()
    if pin_file(tier).exists() and pin_file(tier).read_bytes() == pem:
        return
    print(f"{host}: compare ALL SHA-256 fingerprints with an independently trusted source:", file=sys.stderr)
    for digest in sorted(certs):
        print(digest, file=sys.stderr)
    if input(f"Only after verification, type 'trust {tier}' to enroll: ") != f"trust {tier}":
        raise AuthError(f"{tier}: pins not approved; no login attempted.")
    atomic_write(pin_file(tier), pem)


class Rancher(http.client.HTTPSConnection):
    def __init__(self, tier):
        if not pin_file(tier).is_file():
            raise AuthError(f"{tier}: no trusted certificates. Run tmobile-auth setup locally.")
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        ctx.verify_flags |= ssl.VERIFY_X509_PARTIAL_CHAIN
        ctx.load_verify_locations(cafile=str(pin_file(tier)))
        super().__init__(HOSTS[tier], context=ctx, timeout=12)
        self.tier = tier

    def connect(self):
        # The HTTP Host routes to Rancher; the trusted leaves have a different SAN.
        http.client.HTTPConnection.connect(self)
        self.sock = self._context.wrap_socket(self.sock, server_hostname=TLS_NAME)

    def call(self, path, *, token=None, body=None):
        headers = {"Accept": "application/json"}
        if token:
            headers["Authorization"] = f"Bearer {token}"
        if body:
            headers["Content-Type"] = "application/json"
        try:
            self.request("POST" if body else "GET", path, json.dumps(body) if body else None, headers)
            response = self.getresponse()
            if response.status == 401 and token:
                return None
            if response.status != 200 and not (body and response.status == 201):
                raise AuthError(f"{self.tier}: Rancher returned HTTP {response.status}; no retry.")
            return json.loads(response.read())
        finally:
            self.close()

    def valid(self, token):
        namespace = NAMESPACES[self.tier]
        data = self.call(f"{CLUSTER}/api/v1/namespaces/{namespace}", token=token)
        if data is None:
            return False
        if data.get("kind") != "Namespace" or data.get("metadata", {}).get("name") != namespace:
            raise AuthError(f"{self.tier}: unexpected namespace response.")
        return True

    def login(self, account):
        data = self.call('/v3-public/localProviders/local?action=login', body={
            'username': account['username'], 'password': account['password'],
            'responseType': 'json', 'ttl': DAY * 1000,
        })
        token = data.get('token')
        if not token or not self.valid(token):
            raise AuthError(f"{self.tier}: new session rejected; cache unchanged.")
        until = int(time.time()) + DAY
        if data.get('expiresAt'):
            until = min(until, int(datetime.fromisoformat(data['expiresAt']).timestamp()))
        if until <= time.time() + 60:
            raise AuthError(f"{self.tier}: Rancher session expired immediately.")
        return {'token': token, 'expires': until}


def verified_endpoints(profile):
    # `bw config server` reports only the base URL. Account-specific endpoints
    # take precedence over the global ones. Only jq's exit status leaves it.
    routing_check = r"""
        .global_account_activeAccountId as $id
        | (if $id then .["user_\($id)_environment_environment"] else null end)
          // .global_environment_environment
        | .region == "Self-hosted" and .urls.base == $origin
          and ((.urls.api // ($origin + "/api")) == ($origin + "/api"))
          and ((.urls.identity // ($origin + "/identity")) == ($origin + "/identity"))
          and all(.urls[]; . == null or . == $origin or startswith($origin + "/"))
    """
    result = subprocess.run(['@jq@', '-e', '--arg', 'origin', VAULT_ORIGIN, routing_check,
                             str(profile / 'data.json')], stdin=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=15)
    return result.returncode == 0


def bitwarden_env():
    # An inherited session belongs to its original CLI profile. Never switch that
    # profile's server or forward its session key to a different account.
    env = os.environ.copy()
    if not env.pop('BW_SESSION', None):
        env['BITWARDENCLI_APPDATA_DIR'] = str(VAULT_PROFILE)
        if not VAULT_PROFILE.exists():
            VAULT_PROFILE.mkdir(mode=0o700, parents=True)
            subprocess.run([BW, 'config', 'server', VAULT_ORIGIN, '--nointeraction'],
                           env=env, stdin=subprocess.DEVNULL, capture_output=True, check=True, timeout=15)
    elif not env.get('BITWARDENCLI_APPDATA_DIR'):
        if sys.platform == 'darwin':
            root = Path.home() / 'Library/Application Support'
        else:
            root = Path(env.get('XDG_CONFIG_HOME') or Path.home() / '.config')
        env['BITWARDENCLI_APPDATA_DIR'] = str(root / 'Bitwarden CLI')
    if not verified_endpoints(Path(env['BITWARDENCLI_APPDATA_DIR'])):
        raise AuthError('Wrong Bitwarden server or endpoint override. Refusing login and lookup.')
    server = subprocess.run([BW, 'config', 'server', '--nointeraction'], env=env,
                            stdin=subprocess.DEVNULL, capture_output=True, timeout=15, text=True)
    if server.returncode or server.stdout.strip().rstrip('/') != VAULT_ORIGIN:
        raise AuthError('Wrong Bitwarden server. Refusing login and lookup. Check the CLI profile or unset BW_SESSION.')
    return env


def vault_session():
    env = bitwarden_env()
    if os.environ.get('BW_SESSION'):
        return os.environ['BW_SESSION']
    # Only the user's own terminal may handle the vault login and MFA prompts.
    logged_in = subprocess.run([BW, 'login', '--check', '--nointeraction'], env=env,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0
    command = 'unlock' if logged_in else 'login'
    print('Bitwarden CLI: verified the self-hosted Vaultwarden server.', file=sys.stderr)
    session = subprocess.run([BW, command, '--raw'], env=env, stdout=subprocess.PIPE, text=True)
    key = session.stdout.strip()
    if session.returncode or not key or any(c.isspace() for c in key):
        raise AuthError('Bitwarden was not unlocked. Check the CLI server and login locally.')
    if logged_in:
        sync = subprocess.run([BW, 'sync', '--nointeraction'], env={**env, 'BW_SESSION': key},
                              stdin=subprocess.DEVNULL, capture_output=True, timeout=30)
        if sync.returncode:
            raise AuthError('Vaultwarden sync failed. Not using stale logins.')
    return key


def matches_rancher(entry, host):
    if entry.get('match') == 5:  # Bitwarden: Never match
        return False
    raw = (entry.get('uri') or '').strip()
    try:
        uri = urlsplit(raw if '://' in raw else 'https://' + raw)
    except ValueError:
        return False
    return uri.scheme == 'https' and uri.netloc.lower() in (host, host + ':443')


def account_for(tier, session, interactive=False):
    if not session:
        raise AuthError('No unlocked Bitwarden CLI session. Run tmobile-auth login locally.')
    host = HOSTS[tier]
    env = {**bitwarden_env(), 'BW_SESSION': session}
    # URL matching can include sibling hosts or omit entries saved for a specific path.
    candidates = {}
    for flag, query in [('--url', f'https://{host}'), ('--search', host)]:
        result = subprocess.run([BW, 'list', 'items', flag, query, '--nointeraction'], env=env,
                                stdin=subprocess.DEVNULL, capture_output=True, timeout=30)
        if result.returncode:
            raise AuthError('Bitwarden CLI locked or unavailable. Run tmobile-auth login locally.')
        for item in json.loads(result.stdout):
            candidates[item['id']] = item

    matches = []
    blocked = 0
    for item in candidates.values():
        login = item.get('login') or {}
        if item.get('deletedDate') or item.get('archivedDate') or not any(
                matches_rancher(entry, host) for entry in login.get('uris') or []):
            continue
        if item.get('reprompt') or not login.get('username') or not login.get('password'):
            blocked += 1
        else:
            matches.append(item)
    if not matches:
        if blocked:
            raise AuthError(f'{tier}: {blocked} protected or incomplete login(s) for https://{host}. '
                            'An accessible username and password are required.')
        raise AuthError(f'{tier}: no matching login. Add https://{host} as a URI on the correct '
                        f'Vaultwarden login, then run tmobile-auth setup {tier}.')

    saved = KUBE / f'tmobile-{tier}.item'
    if saved.is_file():
        selected = saved.read_text().strip()
        for item in matches:
            if item['id'] == selected:
                return item['login'], None
        raise AuthError(f'{tier}: saved login no longer matches. Check its URI or remove {saved.name} '
                        'from ~/.kube to select again.')
    first = matches[0]['login']
    if all(item['login']['username'] == first['username'] and item['login']['password'] == first['password']
           for item in matches[1:]):
        return first, None
    message = f'{tier}: multiple logins ({len(matches)}) for https://{host}.'
    if not interactive:
        raise AuthError(message + f' Run tmobile-auth login {tier} in your terminal to select one.')
    print(message, file=sys.stderr)
    choice = getpass('Exact vault item name, username or item ID (hidden; NOT your password): ')
    chosen = [item for item in matches if choice and choice in (item['id'], item['name'], item['login']['username'])]
    if len(chosen) != 1:
        raise AuthError(f'{tier}: selection was not unique. No login attempted. Use the exact item ID.')
    return chosen[0]['login'], str(UUID(chosen[0]['id']))


def credential(tier, session=None, refresh=False):
    client = Rancher(tier)
    CACHE.mkdir(mode=0o700, parents=True, exist_ok=True)
    path = CACHE / f'{tier}.json'
    with (CACHE / f'{tier}.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not refresh and path.exists():
            current = json.loads(path.read_bytes())
            if current['expires'] > time.time() + 60 and client.valid(current['token']):
                return current
        account, selection = account_for(tier, session or os.environ.get('BW_SESSION'),
                                         interactive=session is not None and sys.stdin.isatty())
        fresh = client.login(account)
        if selection:
            atomic_write(KUBE / f'tmobile-{tier}.item', selection.encode())
        atomic_write(path, json.dumps(fresh).encode())
        return fresh


def exec_credential(tier):
    info = json.loads(os.environ.get('KUBERNETES_EXEC_INFO', '{}'))
    cluster = info.get('spec', {}).get('cluster', {})
    if (sys.stdout.isatty() or info.get('apiVersion') != API or cluster.get('server') != server(tier)
            or cluster.get('insecure-skip-tls-verify') or cluster.get('proxy-url')
            or cluster.get('tls-server-name') != TLS_NAME or not pin_file(tier).is_file()
            or cluster.get('certificate-authority-data') != base64.b64encode(pin_file(tier).read_bytes()).decode()):
        raise AuthError('Only the enrolled kubectl context may request this credential.')
    current = credential(tier)
    expiry = datetime.fromtimestamp(current['expires'] - 60, timezone.utc)
    json.dump({'kind': 'ExecCredential', 'apiVersion': API, 'status': {
        'token': current['token'], 'expirationTimestamp': expiry.strftime('%Y-%m-%dT%H:%M:%SZ'),
    }}, sys.stdout)


def configure(path, tiers):
    # kubectl rewrites the copy; unrelated keys never pass through stdout or Python.
    if path.is_symlink() or not path.is_file():
        raise AuthError('Expected an existing regular kubeconfig.')
    with tempfile.NamedTemporaryFile(dir=path.parent, delete_on_close=False) as tmp:
        tmp.close()
        shutil.copyfile(path, tmp.name)

        def config(*args):
            return subprocess.run([KUBECTL, '--kubeconfig', tmp.name, 'config', *args],
                                  capture_output=True, check=True, text=True).stdout.splitlines()

        users = config('get-users')
        for tier in tiers:
            name = 'tmobile-' + tier
            if name in users:
                config('delete-user', name)
            config('set-cluster', name, '--server=' + server(tier), '--tls-server-name=' + TLS_NAME,
                   '--insecure-skip-tls-verify=false', '--certificate-authority=' + str(pin_file(tier)))
            config('set-credentials', name, '--exec-command=' + str(Path(__file__).resolve()),
                   '--exec-arg=exec', '--exec-arg=' + tier, '--exec-interactive-mode=Never',
                   '--exec-provide-cluster-info=true', '--exec-api-version=' + API)
            config('set-context', name, '--cluster=' + name, '--user=' + name)
        os.replace(tmp.name, path)


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    commands.add_parser('vault', help='Configure and verify the self-hosted CLI profile without signing in')
    for command, help_text in (
        ('setup', 'Verify TLS fingerprints, log in and install each verified context'),
        ('login', 'Unlock Bitwarden locally and refresh Rancher sessions'),
        ('check', 'Check namespace access without prompting or logging in'),
        ('configure', 'Install the exec contexts in a kubeconfig'),
    ):
        sub = commands.add_parser(command, help=help_text)
        if command == 'configure':
            sub.add_argument('path', type=Path)
        sub.add_argument('tier', nargs='?', choices=HOSTS, help='Default: both environments')
    commands.add_parser('exec', help='Credential transport for kubectl').add_argument('tier', choices=HOSTS)
    args = parser.parse_args()
    tiers = [args.tier] if getattr(args, 'tier', None) else HOSTS
    if args.command == 'configure':
        configure(args.path, tiers)
    elif args.command == 'exec':
        exec_credential(args.tier)
    elif args.command == 'vault':
        bitwarden_env()
        print('Bitwarden CLI: verified the self-hosted Vaultwarden server.')
    elif args.command == 'check':
        for tier in tiers:
            client = Rancher(tier)
            path = CACHE / f'{tier}.json'
            if not path.is_file():
                raise AuthError(f'{tier}: no session. Run tmobile-auth login locally.')
            current = json.loads(path.read_bytes())
            if current['expires'] <= time.time() + 60 or not client.valid(current['token']):
                raise AuthError(f'{tier}: expired session. Run tmobile-auth login locally.')
            print(f'{tier}: namespace verified')
    else:
        if args.command == 'setup':
            if not sys.stdin.isatty():
                raise AuthError('Run setup in your terminal to verify server identities.')
            for tier in tiers:
                enroll(tier)
        if not sys.stdin.isatty() and not os.environ.get('BW_SESSION'):
            raise AuthError('Unlock the Bitwarden CLI locally first.')
        session = vault_session()
        for tier in tiers:
            credential(tier, session, refresh=args.command == 'login')
            print(f'{tier}: namespace verified')
            if args.command == 'setup':
                configure(KUBE / 'config', [tier])
                print(f'Installed tmobile-{tier}. Current context preserved.')


if __name__ == '__main__':
    try:
        main()
    except AuthError as error:
        sys.exit(str(error))
    except ssl.SSLError:
        sys.exit('TLS verification failed. Check ingress rotation and re-enroll only verified certificates.')
    except (OSError, ValueError, KeyError, TypeError, http.client.HTTPException, subprocess.SubprocessError) as error:
        sys.exit(f'Authentication helper stopped ({type(error).__name__}); no sensitive diagnostics printed.')
    except (EOFError, KeyboardInterrupt):
        sys.exit('Cancelled.')
