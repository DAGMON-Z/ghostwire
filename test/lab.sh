#!/usr/bin/env bash
# shellcheck disable=SC2015
# =============================================================================
#  Ghostwire lab: test the whole VPN on one Linux machine. No server needed.
#
#   [gw-phone] ==== simulated Egypt <-> Europe link ==== [gw-vps] ======= [gw-web]
#   198.51.100.2      (delay / loss / speed limit)    198.51.100.1  203.0.113.1  203.0.113.2
#   your phone                                        real Ghostwire server     "the internet"
#
#  1. Speed + latency: no VPN vs Hysteria2 vs Turbo vs Reality (vs AmneziaWG if
#     installed) on fiber / mobile / bad-network conditions
#  2. Censorship: blocks UDP mid-use and times the automatic switch to Reality
#  3. Port hopping: confirms Hysteria2 traffic arrives on the hopping ports
#
#  Usage:  sudo bash test/lab.sh [--quick]     (--quick = mobile conditions only)
#          sudo bash test/lab.sh --hold      (keep it running; try things as the phone)
#  Arch:   sudo pacman -S sing-box iproute2 iptables-nft python curl openssl
# =============================================================================
set -euo pipefail
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY no_proxy NO_PROXY

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GW_PY="$ROOT/server/ghostwire.py"
PH=gw-phone VP=gw-vps WB=gw-web
PH_IP=198.51.100.2 VP_IP=198.51.100.1 VP_IP2=203.0.113.1 WB_IP=203.0.113.2
HOP_RANGE="20000:40000"
BLOB_MB=64
QUICK=0; [[ "${1:-}" == "--quick" ]] && QUICK=1
HOLD=0;  [[ "${1:-}" == "--hold" ]] && HOLD=1      # keep the lab up for manual tests
CLIENT_PID="" WORK=""

log()  { printf '\033[1;36m[lab]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[lab]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[lab]\033[0m %s\n' "$*" >&2; exit 1; }
nsx()  { ip netns exec "$@"; }
wait_listen() {  # ns t|u port : wait until a service really accepts connections
  for _ in $(seq 1 120); do
    ip netns exec "$1" ss -Hln"$2" "sport = :$3" | grep -q . && return 0
    sleep 0.25
  done
  die "service $2/$3 in $1 did not start (see logs: LAB_KEEP_LOGS=1)"
}

cleanup() {
  rm -f /tmp/ghostwire-lab.hold
  local ns sig
  # Kill EVERYTHING running inside the lab networks, then delete them.
  for sig in TERM KILL; do
    for ns in "$PH" "$VP" "$WB"; do
      ip netns list | grep -qw "$ns" && { ip netns pids "$ns" | xargs -r kill "-$sig" 2>/dev/null || true; }
    done
    sleep 0.5
  done
  wait 2>/dev/null || true
  for ns in "$PH" "$VP" "$WB"; do ip netns del "$ns" 2>/dev/null || true; rm -rf "/etc/netns/$ns"; done
  if [[ -n "$WORK" && "${LAB_KEEP_LOGS:-0}" == "1" ]]; then
    echo "logs kept in $WORK"
  elif [[ -n "$WORK" ]]; then
    rm -rf "$WORK"
  fi
  return 0
}

[[ $EUID -eq 0 ]] || die "Run as root: sudo bash test/lab.sh"
for c in sing-box ip tc iptables python3 curl openssl; do
  command -v "$c" >/dev/null || die "Missing '$c'. Arch: sudo pacman -S sing-box iproute2 iptables-nft python curl openssl"
done
[[ -f "$GW_PY" ]] || die "server/ghostwire.py not found (run from the ghostwire folder)"
trap cleanup EXIT
cleanup
WORK="$(mktemp -d /tmp/ghostwire-lab.XXXXXX)"

# ---------------------------------------------------------------- network
log "Building the virtual network..."
for ns in "$PH" "$VP" "$WB"; do ip netns add "$ns"; nsx "$ns" ip link set lo up; done
ip link add p0 type veth peer name v0
ip link add v1 type veth peer name w0
ip link set p0 netns "$PH"; ip link set v0 netns "$VP"; ip link set v1 netns "$VP"; ip link set w0 netns "$WB"
nsx "$PH" ip addr add "$PH_IP/24" dev p0;  nsx "$PH" ip link set p0 up
nsx "$VP" ip addr add "$VP_IP/24" dev v0;  nsx "$VP" ip link set v0 up
nsx "$VP" ip addr add "$VP_IP2/24" dev v1; nsx "$VP" ip link set v1 up
nsx "$WB" ip addr add "$WB_IP/24" dev w0;  nsx "$WB" ip link set w0 up
nsx "$PH" ip route add default via "$VP_IP"
nsx "$WB" ip route add default via "$VP_IP2"
nsx "$VP" ip route add default via "$WB_IP"     # the VPS's uplink to "the internet"
nsx "$VP" sysctl -qw net.ipv4.ip_forward=1      # no-VPN baseline is routed through the same link
mkdir -p "/etc/netns/$VP" "/etc/netns/$PH"
printf '127.0.0.1 localhost\n%s web.lab lab-target.test\n' "$WB_IP" > "/etc/netns/$VP/hosts"
echo "nameserver 127.0.0.1" > "/etc/netns/$VP/resolv.conf"
printf '127.0.0.1 localhost\n' > "/etc/netns/$PH/hosts"
echo "nameserver 172.19.0.2" > "/etc/netns/$PH/resolv.conf"   # answered by the VPN (FakeIP)

IPV6=1
nsx "$PH" sysctl -qw net.ipv6.conf.all.disable_ipv6=0 2>/dev/null || true
nsx "$PH" test -e /proc/net/if_inet6 || IPV6=0
((IPV6)) || warn "IPv6 is disabled here: the lab client uses IPv4 only (your real profile keeps IPv6)."

NETEM=1
nsx "$PH" tc qdisc add dev p0 root netem delay 1ms 2>/dev/null && nsx "$PH" tc qdisc del dev p0 root || NETEM=0
((NETEM)) || warn "netem not available: simulating packet loss only (no delay or speed limit)."

# ---------------------------------------------------------------- "internet"
mkdir -p "$WORK/www"
head -c "${BLOB_MB}M" /dev/urandom > "$WORK/www/blob"
echo ok > "$WORK/www/small"; : > "$WORK/www/generate_204"
ip netns exec "$WB" python3 -m http.server 80 --bind "$WB_IP" --directory "$WORK/www" >"$WORK/web.log" 2>&1 &
# The fake internet's DNS (clients look names up through the tunnel, like real profiles do with 1.1.1.1)
ip netns exec "$WB" python3 "$ROOT/test/lab-dns.py" "$WB_IP" "web.lab=$WB_IP" "lab-target.test=$WB_IP" >"$WORK/dns.log" 2>&1 &
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 \
  -keyout "$WORK/target.key" -out "$WORK/target.crt" -subj "/CN=lab-target.test" 2>/dev/null
ip netns exec "$WB" openssl s_server -accept 443 -cert "$WORK/target.crt" -key "$WORK/target.key" \
  -tls1_3 -alpn h2,http/1.1 -www -quiet </dev/null >"$WORK/target.log" 2>&1 &   # like a real HTTP/2 site
wait_listen "$WB" t 80
wait_listen "$WB" t 443

# ---------------------------------------------------------------- Ghostwire server
log "Generating keys and configs with the real Ghostwire generator..."
AWG_LAB=0
if command -v awg-quick >/dev/null && command -v awg >/dev/null \
   && { modprobe amneziawg 2>/dev/null || command -v amneziawg-go >/dev/null; }; then AWG_LAB=1; fi
secret_args=(secrets --file "$WORK/state.env" --reality-sni lab-target.test)
((AWG_LAB)) && secret_args+=(--awg)
python3 "$GW_PY" "${secret_args[@]}"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 \
  -keyout "$WORK/hy2.key" -out "$WORK/hy2.crt" -subj "/CN=www.bing.com" \
  -addext "subjectAltName=DNS:www.bing.com" 2>/dev/null
python3 "$GW_PY" build --file "$WORK/state.env" --ip "$VP_IP" --wan-if v1 \
  --cert "$WORK/hy2.crt" --key "$WORK/hy2.key" --hop-range "$HOP_RANGE" \
  --out-dir "$WORK/build" --test-url http://web.lab/generate_204 --remote-dns "udp://$WB_IP" >/dev/null
sing-box check -c "$WORK/build/server-singbox.json" || die "server config invalid"
sing-box check -c "$WORK/build/ghostwire-mobile.json" || die "client profile invalid"
ip netns exec "$VP" sing-box run -c "$WORK/build/server-singbox.json" >"$WORK/server.log" 2>&1 &
nsx "$VP" iptables -t nat -A PREROUTING -i v0 -p udp --dport "$HOP_RANGE" -j REDIRECT --to-ports 443
wait_listen "$VP" t 443
wait_listen "$VP" u 443

# Client variants: the real mobile profile with the path forced (or auto) and a
# local control API so the lab can see which path is active.
make_variant() {  # name default_outbound [turbo_mbps]
  python3 - "$WORK/build/ghostwire-mobile.json" "$WORK/client-$1.json" "$2" "${3:-0}" "$IPV6" <<'PY'
import json, sys
src, dst, default, turbo, ipv6 = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]), sys.argv[5] == "1"
p = json.load(open(src))
if not ipv6:
    p["inbounds"][0]["address"] = [a for a in p["inbounds"][0]["address"] if ":" not in a]
for o in p["outbounds"]:
    if o["tag"] == "proxy":
        o["default"] = default
    if o["tag"] == "hysteria2" and turbo:
        o["down_mbps"] = o["up_mbps"] = turbo
p["experimental"] = {"clash_api": {"external_controller": "127.0.0.1:9090"}}
json.dump(p, open(dst, "w"), indent=2)
PY
}

start_client() {  # variant
  ip netns exec "$PH" sing-box run -c "$WORK/client-$1.json" >"$WORK/client-$1.log" 2>&1 & CLIENT_PID=$!
  for _ in $(seq 1 40); do
    nsx "$PH" curl -s --max-time 2 -o /dev/null http://web.lab/small && return 0
    sleep 0.5
  done
  return 1
}
stop_client() {
  if [[ -n "$CLIENT_PID" ]]; then
    kill "$CLIENT_PID" 2>/dev/null || true
    wait "$CLIENT_PID" 2>/dev/null || true
  fi
  ip netns pids "$PH" | xargs -r kill 2>/dev/null || true    # nothing may survive between tests
  CLIENT_PID=""; sleep 0.5
}
active_path() {
  nsx "$PH" curl -s --max-time 2 http://127.0.0.1:9090/proxies/auto \
    | python3 -c 'import sys,json; print(json.load(sys.stdin).get("now","?"))' 2>/dev/null || echo "?"
}

# ---------------------------------------------------------------- measurements
set_conditions() {  # delay_ms jitter_ms loss_pct rate_mbit   (applied in BOTH directions)
  local d=$1 j=$2 l=$3 r=$4
  if ((NETEM)); then
    local args=(delay "${d}ms")
    [[ "$j" != "0" ]] && args+=("${j}ms")
    [[ "$l" != "0" ]] && args+=(loss "${l}%")
    args+=(rate "${r}mbit")
    nsx "$PH" tc qdisc replace dev p0 root netem "${args[@]}"
    nsx "$VP" tc qdisc replace dev v0 root netem "${args[@]}"
  else
    nsx "$PH" iptables -t mangle -F PREROUTING; nsx "$VP" iptables -t mangle -F PREROUTING
    if [[ "$l" != "0" ]]; then
      local prob; prob="$(awk -v l="$l" 'BEGIN { printf "%.4f", l / 100 }')"
      nsx "$PH" iptables -t mangle -A PREROUTING -i p0 -m statistic --mode random --probability "$prob" -j DROP
      nsx "$VP" iptables -t mangle -A PREROUTING -i v0 -m statistic --mode random --probability "$prob" -j DROP
    fi
  fi
}

measure() {  # base_url -> "Mbps ms"
  local lat=() t mbps
  for _ in 1 2 3 4 5; do
    t="$(nsx "$PH" curl -s -o /dev/null --max-time 5 -w '%{time_total}' "$1/small" || echo 5)"
    lat+=("$t")
  done
  t="$(printf '%s\n' "${lat[@]}" | sort -n | sed -n 3p)"     # median
  mbps="$(nsx "$PH" curl -s -o /dev/null --max-time 20 -w '%{speed_download}' "$1/blob" || true)"
  awk -v b="${mbps:-0}" -v t="$t" 'BEGIN { printf "%.1f %.0f", b * 8 / 1e6, t * 1000 }'
}

cell() {  # "Mbps ms" [baseline "Mbps ms"] -> formatted cell with % of no-VPN speed
  [[ "$1" == FAIL* || "$1" == n/a* ]] && { printf '%-26s' "$1"; return; }
  awk -v m="${1% *}" -v l="${1#* }" -v b="${2:-}" 'BEGIN {
    pct = (b != "" && b + 0 > 0) ? sprintf(" %3d%%", m / b * 100) : "     "
    printf "%7.1f Mbps %4d ms%s", m, l, pct }'
}

declare -A ROWS
run_scenario() {  # label delay jitter loss rate
  local label=$1 r=$5 base h t re a=""
  set_conditions "$2" "$3" "$4" "$5"
  log "Scenario '$label': RTT ~$(( $2 * 2 )) ms, loss $4%, ${r} Mbit/s$( ((NETEM)) || echo ' (loss only)')"
  base="$(measure "http://$WB_IP")"
  make_variant hy2 hysteria2;            start_client hy2  && h="$(measure http://web.lab)"  || h="FAIL"; stop_client
  if ((NETEM)); then   # Turbo sizes its window from real delay: meaningless without netem
    make_variant turbo hysteria2 $(( r * 9 / 10 > 0 ? r * 9 / 10 : 1 ))
    start_client turbo && t="$(measure http://web.lab)" || t="FAIL"; stop_client
  else
    t="n/a (needs netem)"
  fi
  make_variant reality reality;          start_client reality && re="$(measure http://web.lab)" || re="FAIL"; stop_client
  if ((AWG_LAB)); then a="$(awg_measure || echo FAIL)"; fi
  local b="${base% *}"
  ROWS[$label]="$(printf '%-7s %s | %s | %s | %s' "$label" "$(cell "$base")" "$(cell "$h" "$b")" "$(cell "$t" "$b")" "$(cell "$re" "$b")")${a:+ | $(cell "$a" "$b")}"
}

awg_measure() {
  mkdir -p "$WORK/awgs" "$WORK/awgc"
  cp "$WORK/build/awg0.conf" "$WORK/awgs/awg0.conf"
  grep -v '^DNS' "$WORK/build/ghostwire-awg.conf" > "$WORK/awgc/awg0.conf"
  nsx "$VP" awg-quick up "$WORK/awgs/awg0.conf" >/dev/null 2>&1 || return 1
  nsx "$PH" awg-quick up "$WORK/awgc/awg0.conf" >/dev/null 2>&1 || { nsx "$VP" awg-quick down "$WORK/awgs/awg0.conf" >/dev/null 2>&1; return 1; }
  sleep 1
  local res; res="$(measure "http://$WB_IP")"
  nsx "$PH" awg-quick down "$WORK/awgc/awg0.conf" >/dev/null 2>&1 || true
  nsx "$VP" awg-quick down "$WORK/awgs/awg0.conf" >/dev/null 2>&1 || true
  echo "$res"
}

# ---------------------------------------------------------------- hold mode
if ((HOLD)); then
  set_conditions 35 5 1 40
  echo "$WORK" > /tmp/ghostwire-lab.hold
  log "Lab is up with mobile conditions. Server $VP_IP, profiles in $WORK/build"
  log "Act as the phone: sudo ip netns exec $PH <command>"
  log "Press Enter or Ctrl+C to tear everything down."
  read -r _ || sleep infinity
  exit 0
fi

# ---------------------------------------------------------------- run
if ((QUICK)); then
  run_scenario mobile 35 5 1 40
else
  run_scenario fiber 30 0 0 100
  run_scenario mobile 35 5 1 40
  run_scenario bad 50 10 4 20
fi

HOPPED="$(nsx "$VP" iptables -t nat -L PREROUTING -v -n -x | awk '/REDIRECT/ { print $1; exit }')"

log "Censorship test: blocking all UDP while connected..."
set_conditions 35 5 1 40
make_variant auto auto
FAILOVER="FAIL"
if start_client auto; then
  sleep 3
  BEFORE="$(active_path)"
  nsx "$VP" iptables -t raw -I PREROUTING -i v0 -p udp -j DROP     # silent, like a real censor
  t0=$(date +%s)
  FAILOVER="FAIL: no recovery within 120 s (path stayed: $BEFORE)"
  while (( $(date +%s) - t0 < 120 )); do
    if nsx "$PH" curl -s --max-time 2 -o /dev/null http://web.lab/small; then
      FAILOVER="recovered in $(( $(date +%s) - t0 )) s (path: $BEFORE -> $(active_path))"; break
    fi
    sleep 1
  done
  nsx "$VP" iptables -t raw -D PREROUTING -i v0 -p udp -j DROP
  stop_client
fi

# ---------------------------------------------------------------- report
echo
printf '\033[1m%-7s %-26s | %-26s | %-26s | %-26s%s\033[0m\n' "network" "  No VPN" "  Hysteria2 (% of no-VPN)" "  Turbo" "  Reality" \
  "$( ((AWG_LAB)) && printf ' | %-26s' '  AmneziaWG')"
for k in fiber mobile bad; do [[ -n "${ROWS[$k]:-}" ]] && echo "${ROWS[$k]}"; done
echo
echo "Port hopping : ${HOPPED:-0} Hysteria2 connections arrived on hopping ports ${HOP_RANGE/:/-} (new port every 30 s)"
echo "Censorship   : $FAILOVER"
((AWG_LAB)) || echo "AmneziaWG    : not tested (install amneziawg-tools + amneziawg-dkms or amneziawg-go to include it)"
((NETEM)) || echo "Note         : no delay/speed emulation on this kernel; numbers show protocol overhead only"
