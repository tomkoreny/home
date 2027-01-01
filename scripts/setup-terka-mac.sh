#!/bin/bash
# Turns Terka's MacBook into the host darwinConfigurations.terka
# (systems/aarch64-darwin/terka). Pasted into Terminal there, by her:
#
#   /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/tomkoreny/home/main/scripts/setup-terka-mac.sh)"
#
# Running it again is safe: what is done stays as it is, and the public values
# at the end are printed once more. `REF=<branch or commit>` in front takes the
# host from there instead of main; the daily upgrades follow main all the same.
#
# It talks to her, so in Czech. It runs under macOS's own bash 3.2, and up to
# the question whether to go on it only reads.
set -euo pipefail

REPO=tomkoreny/home
REF=${REF:-main}
HOST=terka
WANT_USER=terka
WANT_HOME=/Users/terka
MIN_MACOS=14
MIN_FREE_GB=15
NIX=/nix/var/nix/profiles/default/bin/nix
# Determinate Systems' Apple developer team, which signs their package.
NIX_PKG_URL=https://install.determinate.systems/determinate-pkg/stable/Universal
NIX_PKG_TEAM=X3JQ4VPJZ6

say() { printf '%s\n' "$*"; }
step() { printf '\n== %s\n' "$*"; }
stop() {
  printf '\nKONEC: %s\n' "$*" >&2
  exit 1
}

# Each of these differs from what the host is written for. All are told at once.
check() {
  local problems=() version free
  if [ "$(uname -s)" != Darwin ]; then
    stop "Tohle není Mac. Nic se nezměnilo."
  fi
  if [ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" != 1 ]; then
    problems+=("Procesor není Apple Silicon, nastavení je jen pro něj.")
  fi
  version=$(sw_vers -productVersion)
  if [ "${version%%.*}" -lt "$MIN_MACOS" ]; then
    problems+=("macOS je $version, potřeba je aspoň $MIN_MACOS. Nejdřív ho aktualizuj.")
  fi
  if [ "$(id -un)" != "$WANT_USER" ]; then
    problems+=("Účet se jmenuje $(id -un), nastavení počítá s účtem $WANT_USER.")
  elif [ "$(dscl . -read "/Users/$WANT_USER" NFSHomeDirectory | sed 's/^NFSHomeDirectory: //')" != "$WANT_HOME" ]; then
    problems+=("Domovská složka je $HOME, nastavení počítá s $WANT_HOME.")
  fi
  if ! id -Gn | tr ' ' '\n' | grep -qx admin; then
    problems+=("Účet $(id -un) není správce počítače.")
  fi
  if [ "$(launchctl managername)" != Aqua ]; then
    problems+=("Spusť to v Terminálu přímo na tomhle Macu, ne přes ssh.")
  fi
  if [ -e /run/current-system ] && [ ! -e /run/current-system/sw/bin/darwin-system-upgrade ]; then
    problems+=("Na Macu už je jiné nastavení nix-darwin (/run/current-system).")
  fi
  if [ -e /nix/var/nix/profiles/default ] && [ ! -x /usr/local/bin/determinate-nixd ]; then
    problems+=("Nix tu už je, ale od jiného instalátoru než Determinate.")
  fi
  if [ ! -e /Library/LaunchDaemons/org.nixos.yggdrasil.plist ] && pgrep -x yggdrasil >/dev/null; then
    problems+=("Už tu běží jiný Yggdrasil.")
  fi
  if dscl . -read /Groups/com.apple.access_ssh >/dev/null 2>&1 &&
    ! dseditgroup -o checkmember -m "$(id -un)" com.apple.access_ssh >/dev/null 2>&1; then
    problems+=("Vzdálené přihlášení je povolené jen vybraným účtům a $(id -un) mezi nimi není.")
  fi
  free=$(df -g /System/Volumes/Data | awk 'NR == 2 { print $4 }')
  if [ "$free" -lt "$MIN_FREE_GB" ]; then
    problems+=("Na disku je volných $free GB, potřeba je aspoň $MIN_FREE_GB GB.")
  fi
  if [ ${#problems[@]} -gt 0 ]; then
    printf '\nTenhle Mac se liší od toho, s čím nastavení počítá:\n' >&2
    printf '  - %s\n' "${problems[@]}" >&2
    stop "Nic se nezměnilo. Pošli tenhle výpis Tomovi."
  fi
}

find_commit() {
  COMMIT=$(curl -fsSL -H 'Accept: application/vnd.github.sha' \
    "https://api.github.com/repos/$REPO/commits/$REF") ||
    stop "Nejde načíst $REPO ($REF) z GitHubu. Nic se nezměnilo."
  case $COMMIT in
  *[!0-9a-f]* | '') stop "GitHub vrátil něco jiného než verzi. Nic se nezměnilo." ;;
  esac
  curl -fsSL -o /dev/null "https://raw.githubusercontent.com/$REPO/$COMMIT/systems/aarch64-darwin/$HOST/default.nix" ||
    stop "Ve verzi $REF ještě není nastavení pro tenhle Mac. Nic se nezměnilo."
}

explain() {
  step "Co se teď stane"
  if [ -x "$NIX" ]; then
    say "- Nix už tu je, zůstane."
  else
    say "- Nainstaluje se Nix (podepsaný balíček Determinate Systems): svazek /nix,"
    say "  služba na pozadí a pár řádků v /etc/zshrc a /etc/bashrc."
  fi
  say "- Přibude Tern, OMP a síť Yggdrasil. Z ní se dovnitř dostane jen ssh od"
  say "  Tomova počítače, všechno ostatní se zahodí."
  if launchctl print system/com.openssh.sshd >/dev/null 2>&1; then
    say "- Vzdálené přihlášení už máš zapnuté. Nově pustí jen klíč Tomova počítače:"
    say "  hesla ani klíče z ~/.ssh/authorized_keys už fungovat nebudou."
  else
    say "- Zapne se Vzdálené přihlášení. Pustí jen klíč Tomova počítače, hesla ne."
  fi
  say "- Jednou denně se tohle nastavení samo aktualizuje z github.com/$REPO."
  say "- Tvoje soubory, aplikace, Homebrew, nastavení shellu a macOS zůstanou."
  say ""
  say "Stáhne se pár GB. Mac nech zapnutý, nejlíp na nabíječce. Heslo k účtu"
  say "chce jen sudo tady v Terminálu a při psaní není vidět. Když macOS oznámí"
  say "nové položky na pozadí, nech je povolené."
  say ""
  printf 'Pokračovat? Napiš ano: '
  local answer
  read -r answer </dev/tty || answer=
  case $answer in
  [Aa][Nn][Oo]) ;;
  *) stop "Nic se nezměnilo." ;;
  esac
}

install_nix() {
  [ -x "$NIX" ] && return
  step "Instaluju Nix"
  local dir signature
  dir=$(mktemp -d)
  curl --proto '=https' --tlsv1.2 -fL --progress-bar -o "$dir/Determinate.pkg" "$NIX_PKG_URL" ||
    stop "Nix nejde stáhnout. Nic se nezměnilo."
  signature=$(pkgutil --check-signature "$dir/Determinate.pkg") || true
  case $signature in
  *"Developer ID Installer: "*"($NIX_PKG_TEAM)"*) ;;
  *) stop "Balíček s Nixem nemá podpis Determinate Systems. Nic se nezměnilo." ;;
  esac
  spctl --assess --type install "$dir/Determinate.pkg" ||
    stop "macOS balíček s Nixem odmítl. Nic se nezměnilo."
  sudo /usr/sbin/installer -pkg "$dir/Determinate.pkg" -target / ||
    stop "Instalace Nixu se nepovedla. Spusť příkaz znovu, nebo pošli výpis Tomovi."
  rm -rf "$dir"
  [ -x "$NIX" ] || stop "Nix se nainstaloval, ale chybí $NIX. Pošli výpis Tomovi."
}

# Everything that needs root, in one sudo, so the password is asked for once
# however long the download takes. Gets the commit, the host, the repository
# and the user; no output of it is secret.
as_root() {
  set -euo pipefail
  local commit=$1 host=$2 repo=$3 flake system upgrade link file kept address stage reason
  export HOME=/var/root NIX_REMOTE=daemon
  export PATH=/nix/var/nix/profiles/default/bin:/usr/bin:/bin:/usr/sbin:/sbin
  cd /
  flake="github:$repo/$commit#darwinConfigurations.$host"

  printf '\n== Stahuju a skládám nastavení\n'
  # The script the host upgrades itself with. It is asked to do only its first
  # half here, so that what gets in the way can be told before anything changes.
  upgrade=$(nix --extra-experimental-features 'nix-command flakes' build --no-link --print-out-paths \
    "$flake.config.tomkoreny.darwin.system-upgrade.package")/bin/darwin-system-upgrade
  system=$("$upgrade" --build "$commit")

  # What is in /etc/ssh already can let in more than the relay key. Tried on a
  # copy with the new files added, so that Remote Login stays as it is then.
  stage=$(mktemp -d)
  mkdir "$stage/sshd_config.d"
  for file in /etc/ssh/sshd_config.d/*; do
    if [ ! -e "$file" ]; then continue; fi
    kept=$stage/sshd_config.d/${file##*/}
    # It is moved aside below, and sshd reads it there all the same.
    if [ -e "$system/etc/ssh/sshd_config.d/${file##*/}" ]; then kept=$kept.before-nix-darwin; fi
    cat "$file" >"$kept"
  done
  for file in "$system"/etc/ssh/sshd_config.d/*; do
    cat "$file" >"$stage/sshd_config.d/${file##*/}"
  done
  sed "s#/etc/ssh/sshd_config\.d/#$stage/sshd_config.d/#" /etc/ssh/sshd_config >"$stage/sshd_config"
  if ! reason=$("$system/sw/bin/relay-sshd-check" "$stage" 2>&1); then
    rm -rf "$stage"
    printf '\nCHYBA: V /etc/ssh je nastavení, se kterým by se dovnitř dostal i někdo jiný:\n  %s\n' "$reason" >&2
    printf 'Vzdálené přihlášení zůstalo, jak bylo, a nastavení se nezapnulo. Přibyl jen Nix.\n' >&2
    exit 1
  fi
  rm -rf "$stage"

  printf '\n== Soubory, které už existují a nahradí se\n'
  kept=0
  while IFS= read -r link; do
    file=/etc/${link#"$system"/etc/}
    if [ ! -e "$file" ] && [ ! -L "$file" ]; then continue; fi
    if [ "$(readlink "$file" || true)" = "/etc/static/${file#/etc/}" ]; then continue; fi
    kept=$((kept + 1))
    printf '  %s -> %s.before-nix-darwin\n' "$file" "$file"
    if [ -e "$file.before-nix-darwin" ]; then
      printf '\nCHYBA: %s už existuje, nic nepřepíšu. Pošli výpis Tomovi.\n' "$file.before-nix-darwin" >&2
      exit 1
    fi
  done < <(find -H "$system/etc" -type l)
  if [ "$kept" = 0 ]; then printf '  žádné\n'; fi
  while IFS= read -r link; do
    file=/etc/${link#"$system"/etc/}
    if [ ! -e "$file" ] && [ ! -L "$file" ]; then continue; fi
    if [ "$(readlink "$file" || true)" = "/etc/static/${file#/etc/}" ]; then continue; fi
    mv "$file" "$file.before-nix-darwin"
  done < <(find -H "$system/etc" -type l)

  printf '\n== Zapínám nastavení\n'
  "$upgrade" "$commit"

  printf '\n== Kontroluju\n'
  # The activation did this before it opened ssh. Again, because a second run
  # with nothing new activates nothing.
  if ! reason=$(/run/current-system/sw/bin/relay-sshd-check 2>&1); then
    printf '\nCHYBA: ssh by pustilo i někoho jiného, tak jsem Vzdálené přihlášení vypnul:\n  %s\n' "$reason" >&2
    exit 1
  fi
  address=
  # The socket is set in modules/darwin/privacy-networks. It is not the one
  # yggdrasilctl tries by itself.
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    address=$(/run/current-system/sw/bin/yggdrasilctl -endpoint=unix:///var/run/yggdrasil.sock -json getSelf 2>/dev/null |
      sed -n 's/^ *"address": "\([0-9a-f:]*\)".*/\1/p') || true
    if [ -n "$address" ]; then break; fi
    sleep 3
  done
  if [ -z "$address" ]; then
    printf '\nCHYBA: Yggdrasil neodpovídá. Bez svého filtru se schválně nespustí. Konec jeho výpisu:\n' >&2
    tail -n 5 /var/log/yggdrasil.log >&2 || true
    exit 1
  fi
  printf '%s\n' "$address" >/var/db/system-upgrade/address
  chmod 644 /var/db/system-upgrade/address
}

check_tern() {
  local tries=0
  until "/etc/profiles/per-user/$WANT_USER/bin/tern" inspect --json >/dev/null 2>&1; do
    tries=$((tries + 1))
    [ "$tries" -lt 20 ] || stop "Nastavení je zapnuté, ale Tern neběží. Pošli výpis Tomovi."
    sleep 2
  done
}

summary() {
  local key=/etc/ssh/ssh_host_ed25519_key.pub
  step "Hotovo"
  say "Tern, OMP, Yggdrasil a ssh běží a po restartu se zapnou samy."
  say ""
  say "Co teď udělej ty:"
  say "  1. Přihlas OMP ke svému účtu. Spusť tohle a v něm napiš /login:"
  say "       /etc/profiles/per-user/$WANT_USER/bin/omp"
  say "  2. Pošli Tomovi tyhle tři řádky. Nic z toho není tajné:"
  say ""
  say "       adresa:  $(cat /var/db/system-upgrade/address)"
  say "       klíč:    $(cut -d' ' -f1,2 "$key")"
  say "       otisk:   $(ssh-keygen -lf "$key" | awk '{ print $2 }')"
  say ""
  say "Okno Ternu, když ho budeš chtít:"
  say "  open /etc/profiles/per-user/$WANT_USER/Applications/Tern.app"
}

main() {
  step "Kontroluju Mac, zatím se nic nemění"
  check
  find_commit
  say "V pořádku. Nastavení: github.com/$REPO, $REF, verze ${COMMIT:0:12}"
  explain
  # Awake until this ends, or a long download stops half way.
  caffeinate -i -w $$ &
  install_nix
  sudo /bin/bash -c "$(declare -f as_root); as_root \"\$@\"" setup "$COMMIT" "$HOST" "$REPO" ||
    stop "Nedokončeno. Důvod je ve výpisu výš. Příkaz jde spustit znovu."
  check_tern
  summary
}

main
