# shellcheck shell=bash
# Borrow a missing IP family over the working one. Never send Yggdrasil's
# own connections through the WireGuard tunnel that runs over them.
# default.nix supplies WG_INTERFACE, INGRESS, PEER_HOSTS, RESTART_LABELS
# and TIMEOUT. Only unscoped traffic is switched here; explicit interface
# bindings let us test the physical network and the backup independently.
set -u -o pipefail

ROUTE=/sbin/route
NETSTAT=/usr/sbin/netstat
NC=/usr/bin/nc
LAUNCHCTL=/bin/launchctl
DSCACHEUTIL=/usr/bin/dscacheutil
SLEEP=/bin/sleep
RM=/bin/rm

INTERVAL=5
FAILS_TO_ACTIVATE=2
OKS_TO_DEACTIVATE=3
PROBE_V4=(1.1.1.1 8.8.8.8)
PROBE_V6=(2606:4700:4700::1111 2001:4860:4860::8888)
PROBE_PORT=443
PROBE_TIMEOUT=3
STATE_FILE=/var/run/home-tunnel-failover.state

# ACTIVE is 0, 4 or 6. Only one family can need a usable backup at a time.
ACTIVE=0 STOP=0 FAMILY=4
declare -A FAILS=([4]=0 [6]=0) OKS=([4]=0 [6]=0)
declare -A UPLINK_IF=() UPLINK_GW=()
UPLINK= PEER_REFRESH=0
PHYS_IF= PHYS_GW= TUN_IF= PEER_SPEC=
# The routes we own, persisted for cleanup after a crash.
SPLIT_IF= SCOPED= INGRESS_IF=
declare -A HOST_ROUTE=() MOVED=()
declare -A WANT_PEER=()
# Snapshot: unscoped prefixes, host entries and per-interface defaults.
declare -A SPLIT_ON=() HOST_ON=() SCOPED_ON=()
# Problems already reported since the last state change.
declare -A WARNED=()

stamp() {
  printf '%(%Y-%m-%d %H:%M:%S)T %s\n' -1 "$*"
}

# State changes; they re-arm warnings.
log() {
  WARNED=()
  stamp "$*"
}

# Problems that persist across rounds are reported once, not every round.
warn() {
  [[ -n ${WARNED[$*]-} ]] && return
  WARNED[$*]=1
  stamp "$*"
}

# Scoped defaults and other VPNs are not physical uplinks. In particular
# pppd can take the primary default when Wi-Fi disappears.
read_routes() {
  local -a f
  local i af= fi_flags= fi_netif= dest gw flags netif
  UPLINK_IF=() UPLINK_GW=()
  SPLIT_ON=() HOST_ON=() SCOPED_ON=()
  while read -r -a f; do
    case ${f[0]-} in
    Internet:) af=4; continue ;;
    Internet6:) af=6; continue ;;
    esac
    [[ -n $af ]] || continue
    ((${#f[@]} >= 3)) || continue
    if [[ ${f[0]} == Destination ]]; then
      for i in "${!f[@]}"; do
        case ${f[i]} in
        Flags) fi_flags=$i ;;
        Netif) fi_netif=$i ;;
        esac
      done
      continue
    fi
    [[ -n $fi_flags && -n $fi_netif ]] || continue
    dest=${f[0]} gw=${f[1]} flags=${f[fi_flags]-} netif=${f[fi_netif]-}
    if [[ $dest == default ]]; then
      if [[ $flags == *I* ]]; then
        SCOPED_ON[$af:$netif]=$gw
      elif [[ -z ${UPLINK_IF[$af]-} && $netif != @(utun|ppp|ipsec|gif|stf)* ]]; then
        UPLINK_IF[$af]=$netif UPLINK_GW[$af]=$gw
      fi
    elif [[ $flags == *I* ]]; then
      continue
    elif [[ $dest =~ ^(0|128)(\.0)*/1$ ]]; then
      SPLIT_ON[${BASH_REMATCH[1]}.0.0.0/1]=$netif
    elif [[ $dest == 2000::/3 ]]; then
      SPLIT_ON[$dest]=$netif
    elif [[ $flags == *H* ]]; then
      HOST_ON[${dest%/*}]="$gw $flags $netif"
    fi
  done < <("$NETSTAT" -rnW 2>/dev/null)
}

select_family() {
  FAMILY=$1
  PHYS_IF=${UPLINK_IF[$FAMILY]-}
  PHYS_GW=${UPLINK_GW[$FAMILY]-}
  if ((FAMILY == 4)); then
    AF=inet LOOPBACK=127.0.0.1
    PREFIXES=(0.0.0.0/1 128.0.0.0/1)
  else
    # Public unicast only. Leave Yggdrasil (200::/7), LANs and other
    # private overlays on their existing routes.
    AF=inet6 LOOPBACK=::1
    PREFIXES=(2000::/3)
  fi
}

# The utun behind wg-quick's interface, checked the way wg-quick does.
find_tunnel() {
  local name_file=/var/run/wireguard/$WG_INTERFACE.name name=
  TUN_IF=
  [[ -r $name_file ]] || return 0
  read -r name <"$name_file" || [[ -n $name ]] || return 0
  [[ $name == utun* && -S /var/run/wireguard/$name.sock ]] && TUN_IF=$name
  return 0
}

probe() {
  local target
  local -n targets="PROBE_V$1"
  [[ -n $2 ]] || return 1
  for target in "${targets[@]}"; do
    "$NC" "-$1" -z -n -G "$PROBE_TIMEOUT" -b "$2" "$target" "$PROBE_PORT" \
      >/dev/null 2>&1 && return 0
  done
  return 1
}

# Require two failures to switch, three successes to switch back. A
# disconnected network must not make both families depend on the tunnel.
choose_family() {
  local af
  for af in 4 6; do
    if probe "$af" "${UPLINK_IF[$af]-}"; then
      FAILS[$af]=0 OKS[$af]=$((OKS[$af] + 1))
    else
      OKS[$af]=0 FAILS[$af]=$((FAILS[$af] + 1))
    fi
  done

  NEXT=$ACTIVE
  if ((FAILS[4] >= FAILS_TO_ACTIVATE && OKS[6])); then
    NEXT=4
  elif ((FAILS[6] >= FAILS_TO_ACTIVATE && OKS[4])); then
    NEXT=6
  elif ((FAILS[4] >= FAILS_TO_ACTIVATE && FAILS[6] >= FAILS_TO_ACTIVATE)); then
    NEXT=0
  elif ((ACTIVE && OKS[$ACTIVE] >= OKS_TO_DEACTIVATE)); then
    NEXT=0
  fi
}

# Ask the system resolver first. On a single-stack network it can suppress
# addresses of the missing family, so also request that record explicitly.
# Keep existing pins across transient DNS failures and prefix rotations.
resolve_peers() {
  local host ip line type=A field=ip_address
  if ((FAMILY == 6)); then
    type=AAAA field=ipv6_address
  fi
  for host in "${PEER_HOSTS[@]}"; do
    if [[ $host == *:* ]]; then
      ((FAMILY == 6)) && WANT_PEER[$host]=1
    elif [[ $host =~ ^[0-9.]+$ ]]; then
      ((FAMILY == 4)) && WANT_PEER[$host]=1
    else
      local found=0
      while read -r line; do
        if [[ $line == "$field: "* ]]; then
          WANT_PEER[${line#*: }]=1
          found=1
        fi
      done < <("$TIMEOUT" 3 "$DSCACHEUTIL" -q host -a name "$host" 2>/dev/null)
      ((found)) && continue
      while read -r ip; do
        if [[ $type == AAAA && $ip == *:* && $ip =~ ^[0-9a-fA-F:]+$ ]] || [[ $type == A && $ip =~ ^[0-9.]+$ ]]; then
          WANT_PEER[$ip]=1
        fi
      done < <(/usr/bin/dig +short +tries=1 +time=2 "$host" "$type" 2>/dev/null)
    fi
  done
  PEER_REFRESH=$((SECONDS + 60))
}

# Where peer links must go: via the physical gateway (or straight out of a
# gateway-less uplink), or, with no physical route at all, into a reject route
# so the dial fails at once instead of entering the tunnel (wg-quick
# blackholes its endpoint for the same reason).
set_peer_spec() {
  if [[ -z $PHYS_IF ]]; then
    PEER_SPEC=reject
  elif [[ $PHYS_GW == link#* ]]; then
    PEER_SPEC="if $PHYS_IF"
  else
    PEER_SPEC="gw $PHYS_GW"
  fi
}

host_present() {
  local entry=${HOST_ON[$1]-} gw flags netif
  [[ -n $entry ]] || return 1
  read -r gw flags netif <<<"$entry"
  case $2 in
  reject) [[ $flags == *R* ]] ;;
  "if "*) [[ $netif == "${2#if }" ]] ;;
  *) [[ $gw == "${2#gw }" ]] ;;
  esac
}

add_host() {
  local ip=$1 spec=$2 out
  local -a target
  case $spec in
  reject) target=("$LOOPBACK" -reject) ;;
  "if "*) target=(-interface "${spec#if }") ;;
  *) target=("${spec#gw }") ;;
  esac
  if out=$("$ROUTE" -n add "-$AF" -host "$ip" "${target[@]}" 2>&1); then
    HOST_ROUTE[$ip]=$spec
  else
    warn "pinning Yggdrasil peer $ip ($spec) failed: $out"
    return 1
  fi
}

# Deletes the pin only if the table still holds the route we added.
del_host() {
  local ip=$1
  if host_present "$ip" "${HOST_ROUTE[$ip]-}"; then
    "$ROUTE" -n delete "-$AF" -host "$ip" >/dev/null 2>&1
  fi
  unset 'HOST_ROUTE[$ip]'
}

split_present() {
  local prefix
  for prefix in "${PREFIXES[@]}"; do
    [[ ${SPLIT_ON[$prefix]-} == "$1" ]] || return 1
  done
}

add_split() {
  local prefix out
  local -a added=()
  for prefix in "${PREFIXES[@]}"; do
    if out=$("$ROUTE" -n add "-$AF" -net "$prefix" -interface "$1" 2>&1); then
      added+=("$prefix")
    else
      warn "routing $prefix into $1 failed: $out"
      for prefix in "${added[@]}"; do
        "$ROUTE" -n delete "-$AF" -net "$prefix" >/dev/null 2>&1
      done
      return 1
    fi
  done
}

del_split() {
  local prefix
  for prefix in "${PREFIXES[@]}"; do
    if [[ ${SPLIT_ON[$prefix]-} == "$SPLIT_IF" ]]; then
      "$ROUTE" -n delete "-$AF" -net "$prefix" >/dev/null 2>&1
    fi
  done
  SPLIT_IF=
}

# An IPv4-only resolver can return just the private A record for *.home.
# Cover that host, not the rest of the user's working IPv4 connection.
sync_ingress() {
  local want= out
  ((FAMILY == 6)) && want=$SPLIT_IF
  if [[ -n $INGRESS_IF ]]; then
    if host_present "$INGRESS" "if $INGRESS_IF"; then
      [[ $INGRESS_IF == "$want" ]] && return 1
      "$ROUTE" -n delete -inet -host "$INGRESS" >/dev/null 2>&1
    fi
    INGRESS_IF=
    return 0
  fi
  [[ -n $want && -z ${HOST_ON[$INGRESS]-} ]] || return 1
  if out=$("$ROUTE" -n add -inet -host "$INGRESS" -interface "$want" 2>&1); then
    INGRESS_IF=$want
    return 0
  fi
  warn "routing $INGRESS into $want failed: $out"
  return 1
}

# Preserve a physical default for interface-bound probes after the
# unscoped tunnel prefixes take precedence over the primary default.
add_scoped() {
  local out
  [[ -n $PHYS_IF && -z ${SCOPED_ON[$FAMILY:$PHYS_IF]-} ]] || return 1
  if [[ $PHYS_GW == link#* ]]; then
    out=$("$ROUTE" -n add "-$AF" default -interface "$PHYS_IF" -ifscope "$PHYS_IF" 2>&1)
  else
    out=$("$ROUTE" -n add "-$AF" default "$PHYS_GW" -ifscope "$PHYS_IF" 2>&1)
  fi || {
    warn "scoped default via $PHYS_IF failed: $out"
    return 1
  }
  SCOPED="$PHYS_IF $PHYS_GW"
}

# Deletes our scoped default only while the table still holds that route.
del_scoped() {
  local netif=${SCOPED%% *} gw=${SCOPED#* }
  if [[ -n $SCOPED && ${SCOPED_ON[$FAMILY:$netif]-} == "$gw" ]]; then
    "$ROUTE" -n delete "-$AF" default -ifscope "$netif" >/dev/null 2>&1
  fi
  SCOPED=
}

# VPN clients pin their server with a static /32 via the physical gateway.
# openfortivpn always takes the primary default for it (its route lookup
# locks onto the first matching interface, so the more specific 0/1 and
# 128/1 never win), and that pin leads into the dead local path. While IPv4
# goes home, such foreign pins move into the tunnel; switching back returns
# them to the uplink. A client that deletes and re-adds its pin (every
# openfortivpn session) is caught again on the next round.
move_pins() {
  local ip gw flags netif tun_addr moved=1
  local -a target
  [[ -n $SPLIT_IF && -n $PHYS_IF ]] || return 1
  # Gateway form via the tunnel's own address: the Forti gateway is also
  # ppp0's point-to-point peer, so an `-interface` route to it attaches to
  # ppp0 instead of the utun.
  tun_addr=$(/sbin/ifconfig "$SPLIT_IF" 2>/dev/null | /usr/bin/awk '$1 == "inet" {print $2; exit}')
  if [[ -n $tun_addr ]]; then
    target=("$tun_addr")
  else
    target=(-interface "$SPLIT_IF")
  fi
  for ip in "${!HOST_ON[@]}"; do
    [[ $ip == *:* || -n ${HOST_ROUTE[$ip]-} || -n ${WANT_PEER[$ip]-} ]] && continue
    read -r gw flags netif <<<"${HOST_ON[$ip]}"
    [[ $netif == "$PHYS_IF" && $flags == *G* && $flags == *S* ]] || continue
    # Delete and re-add: `route change` keeps the old interface on the
    # entry. In between, the /1 halves already carry the address home.
    "$ROUTE" -n delete -inet -host "$ip" >/dev/null 2>&1
    if "$ROUTE" -n add -inet -host "$ip" "${target[@]}" >/dev/null 2>&1; then
      MOVED[$ip]=$gw
      log "moved the $ip pin (via $gw) into $WG_INTERFACE"
      moved=0
    else
      warn "moving the $ip pin into $WG_INTERFACE failed"
    fi
  done
  return $moved
}

# Returns moved pins that are still in the tunnel to the uplink (or to their
# old gateway when there is no uplink); pins their owner removed are just
# forgotten.
restore_pins() {
  local ip gw flags netif
  for ip in "${!MOVED[@]}"; do
    read -r gw flags netif <<<"${HOST_ON[$ip]-}"
    if [[ $netif == utun* ]]; then
      "$ROUTE" -n delete -inet -host "$ip" >/dev/null 2>&1
      "$ROUTE" -n add -inet -host "$ip" "${PHYS_GW:-${MOVED[$ip]}}" >/dev/null 2>&1 ||
        warn "returning the $ip pin to ${PHYS_GW:-${MOVED[$ip]}} failed"
    fi
    unset 'MOVED[$ip]'
  done
}

save_state() {
  local ip
  if [[ -z $SPLIT_IF && -z $INGRESS_IF && -z $SCOPED && ${#HOST_ROUTE[@]} -eq 0 && ${#MOVED[@]} -eq 0 ]]; then
    "$RM" -f "$STATE_FILE"
    return
  fi
  {
    printf 'family %s\n' "$FAMILY"
    [[ -z $INGRESS_IF ]] || printf 'ingress %s\n' "$INGRESS_IF"
    if [[ -n $SPLIT_IF ]]; then
      printf 'split %s\n' "$SPLIT_IF"
    fi
    if [[ -n $SCOPED ]]; then
      printf 'scoped %s\n' "$SCOPED"
    fi
    for ip in "${!HOST_ROUTE[@]}"; do
      printf 'host %s %s\n' "$ip" "${HOST_ROUTE[$ip]}"
    done
    for ip in "${!MOVED[@]}"; do
      printf 'moved %s %s\n' "$ip" "${MOVED[$ip]}"
    done
  } >"$STATE_FILE"
}

load_state() {
  local kind key spec
  [[ -r $STATE_FILE ]] || return 0
  while read -r kind key spec; do
    case $kind in
    family) FAMILY=$key ;;
    ingress) INGRESS_IF=$key ;;
    split) SPLIT_IF=$key ;;
    scoped) SCOPED="$key $spec" ;;
    host) HOST_ROUTE[$key]=$spec ;;
    moved) MOVED[$key]=$spec ;;
    esac
  done <"$STATE_FILE"
}

# Services that pinned a route to the previous IPv4 path re-resolve it. Stop
# them with SIGTERM and wait, so they remove their own routes: `kickstart -k`
# killed openfortivpn before its cleanup, and its next session then reused the
# stale /32 pin to its gateway on the dead path. KeepAlive only restarts
# failed exits, so start the service again once it is gone.
kickstart() {
  local label out pid i
  for label in "${RESTART_LABELS[@]}"; do
    pid=$("$LAUNCHCTL" print "system/$label" 2>/dev/null | /usr/bin/awk '$1 == "pid" {print $3; exit}')
    if [[ -n $pid ]]; then
      "$LAUNCHCTL" kill TERM "system/$label" >/dev/null 2>&1
      for ((i = 0; i < 20; i++)); do
        /bin/kill -0 "$pid" 2>/dev/null || break
        "$SLEEP" 1
      done
      if /bin/kill -0 "$pid" 2>/dev/null; then
        log "$label ignored SIGTERM for 20s; killing it"
        out=$("$LAUNCHCTL" kickstart -k "system/$label" 2>&1) ||
          log "restarting $label failed: $out"
        continue
      fi
    fi
    out=$("$LAUNCHCTL" kickstart "system/$label" 2>&1) ||
      log "starting $label failed: $out"
  done
}

# Peer pins go in before the tunnel takes traffic and come out last.
reconcile() {
  local ip spec pinned changed=0 switched=0 ready=1

  if ((ACTIVE)); then
    set_peer_spec
    for ip in "${!WANT_PEER[@]}"; do
      spec=${HOST_ROUTE[$ip]-}
      if host_present "$ip" "$PEER_SPEC"; then
        continue
      fi
      if [[ -n $spec ]]; then
        del_host "$ip"
        changed=1
      fi
      if add_host "$ip" "$PEER_SPEC"; then
        changed=1
      else
        ready=0
      fi
    done

    # The routes vanish with their utun when wg-quick restarts; reinstall
    # them on whichever utun it has now.
    if [[ -n $SPLIT_IF ]] && ! { ((ready)) && [[ $SPLIT_IF == "$TUN_IF" ]] && split_present "$SPLIT_IF"; }; then
      del_split
      changed=1
    fi
    if ((ready)) && [[ -z $SPLIT_IF ]]; then
      if ! probe "$FAMILY" "$TUN_IF"; then
        warn "no working IPv$FAMILY path through $WG_INTERFACE yet"
      elif add_split "$TUN_IF"; then
        SPLIT_IF=$TUN_IF
        changed=1 switched=1
        pinned="${!HOST_ROUTE[*]}"
        log "IPv$FAMILY now goes through $WG_INTERFACE ($TUN_IF); Yggdrasil peers kept outside: ${pinned:-none}"
      fi
    fi

    # Keep the bound probe answerable on the current uplink (see add_scoped);
    # reinstall it after an uplink change or if something removed it.
    if [[ -n $SCOPED ]] && [[ $SCOPED != "$PHYS_IF $PHYS_GW" || ${SCOPED_ON[$FAMILY:$PHYS_IF]-} != "$PHYS_GW" ]]; then
      del_scoped
      changed=1
    fi
    [[ -z $SCOPED ]] && add_scoped && changed=1
    ((FAMILY == 4)) && move_pins && changed=1
  else
    if ((${#MOVED[@]})); then
      restore_pins
      changed=1
    fi
    if [[ -n $SPLIT_IF ]]; then
      del_split
      changed=1 switched=1
      log "stopped routing IPv$FAMILY through $WG_INTERFACE"
    fi
    if [[ -n $SCOPED ]]; then
      del_scoped
      changed=1
    fi
    for ip in "${!HOST_ROUTE[@]}"; do
      del_host "$ip"
      changed=1
    done
  fi

  sync_ingress && changed=1
  ((changed)) && save_state
  ((switched && FAMILY == 4)) && kickstart
  return 0
}

# Removes everything recorded as installed, on start (leftovers of a killed
# run) and on stop (nothing should keep steering IPv4 once nobody watches).
teardown() {
  read_routes
  select_family "$FAMILY"
  ACTIVE=0
  reconcile
  "$RM" -f "$STATE_FILE"
}

# Do not install the new family's routes until the old ones are gone.
update_routes() {
  if ((ACTIVE && ACTIVE != NEXT)); then
    select_family "$ACTIVE"
    ACTIVE=0
    reconcile
    WANT_PEER=()
    UPLINK=
    ((NEXT)) && read_routes
  fi
  ((NEXT)) || return 0
  ACTIVE=$NEXT
  select_family "$ACTIVE"
  local uplink="${UPLINK_IF[4]-} ${UPLINK_GW[4]-} ${UPLINK_IF[6]-} ${UPLINK_GW[6]-}"
  if [[ $uplink != "$UPLINK" ]] || ((SECONDS >= PEER_REFRESH)); then
    UPLINK=$uplink
    resolve_peers
  fi
  reconcile
}

# Signals only raise a flag: never tear down half a reconciled table.
trap 'STOP=1' TERM INT HUP

if [[ -s $STATE_FILE ]]; then
  load_state
  log "removing routes left by a previous run"
  teardown
fi
log "started; probing physical IPv4 and IPv6 on port $PROBE_PORT every ${INTERVAL}s"

while ((!STOP)); do
  read_routes
  find_tunnel
  choose_family
  ((STOP)) && break
  update_routes

  # Backgrounded so a signal ends the wait at once instead of after it.
  ((STOP)) || {
    "$SLEEP" "$INTERVAL" &
    wait $!
  }
done

log "stopping"
teardown
exit 0
