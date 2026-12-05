#!/usr/bin/env bash
# shellcheck disable=SC2015
# =============================================================================
#  Ghostwire server installer v0.3 (Ubuntu 22.04/24.04 VPS, e.g. OVH VPS-1)
#
#  Smart path  (sing-box):  VLESS+Reality TCP 443 + Hysteria2 UDP 443 with port
#                           hopping; clients auto-switch to the fastest working one
#  Kernel path (AmneziaWG): WireGuard speed inside the Linux kernel, obfuscated
#                           against DPI, on a random UDP port
#
#  Usage:  sudo bash server/install.sh          (re-run any time: keys are kept)
#  Turbo:  sudo GW_DOWN=80 GW_UP=20 bash server/install.sh   (your real Mbps)
#  Apps get access automatically (no keys to hand out): connect your access service once
#          sudo ACCESS_URL=https://... SYNC_TOKEN=... bash server/install.sh
# =============================================================================
set -euo pipefail

HOP_RANGE="20000:40000"                 # UDP ports redirected to Hysteria2
HY2_SNI="www.bing.com"
REALITY_CANDIDATES=(www.microsoft.com dl.google.com www.apple.com www.samsung.com www.mozilla.org)
GW_DIR="/etc/ghostwire"
STATE="$GW_DIR/secrets.env"
BUILD="$GW_DIR/build"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GW_PY="$SCRIPT_DIR/ghostwire.py"
INSTALL_AWG="${INSTALL_AWG:-1}"
GW_DOWN="${GW_DOWN:-0}"
GW_UP="${GW_UP:-0}"
SYNC_ENV="$GW_DIR/sync.env"
SYNC_PY="/usr/local/lib/ghostwire/ghostwire-sync.py"

log()  { printf '\033[1;32m[ghostwire]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[ghostwire]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[ghostwire]\033[0m %s\n' "$*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "Run as root: sudo bash server/install.sh"
command -v apt-get >/dev/null || die "Ubuntu/Debian required."
[[ -f "$GW_PY" ]] || die "ghostwire.py must be next to install.sh (copy the whole server/ folder)"

# Reality briefly involves its camouflage site in each handshake, so pick the
# candidate with the fastest TLS 1.3 + HTTP/2 handshake from THIS server.
pick_reality_target() {
  local best="" best_t=999 d ver t
  for d in "${REALITY_CANDIDATES[@]}"; do
    read -r ver t < <(curl -so /dev/null --tlsv1.3 --http2 --max-time 5 \
      -w '%{http_version} %{time_appconnect}\n' "https://$d/" 2>/dev/null || echo "0 999")
    [[ "$ver" == "2" ]] || continue
    if awk -v a="$t" -v b="$best_t" 'BEGIN { exit !(a < b) }'; then best="$d"; best_t="$t"; fi
  done
  echo "${best:-${REALITY_CANDIDATES[0]}}"
}

install_awg() {
  apt-get install -y software-properties-common python3-launchpadlib gnupg2 "linux-headers-$(uname -r)" &&
  add-apt-repository -y ppa:amnezia/ppa &&
  apt-get install -y amneziawg amneziawg-tools &&
  modprobe amneziawg
}

# ---------- 1. packages --------------------------------------------------------
log "Installing packages..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y curl openssl python3 qrencode iptables iptables-persistent
if ! command -v sing-box >/dev/null; then
  curl -fsSL https://sing-box.app/install.sh | sh
fi
command -v sing-box >/dev/null || die "sing-box install failed"
log "sing-box $(sing-box version | head -1 | awk '{print $NF}')"

AWG_OK=0
if [[ "$INSTALL_AWG" == "1" ]]; then
  log "Installing AmneziaWG (kernel module)..."
  if install_awg; then AWG_OK=1; else
    warn "AmneziaWG isn't available for this kernel. Continuing without it (the smart profile doesn't need it)."
  fi
fi

# ---------- 2. network facts ---------------------------------------------------
PUBLIC_IP="$(curl -4 -fsS --max-time 10 https://api.ipify.org || true)"
[[ -n "$PUBLIC_IP" ]] || die "Could not detect public IP"
WAN_IF="$(ip -o -4 route get 1.1.1.1 | sed -n 's/.* dev \([^ ]*\).*/\1/p')"
[[ -n "$WAN_IF" ]] || die "Could not detect network interface"
log "Public IP $PUBLIC_IP on $WAN_IF"

# ---------- 3. keys and state (created once, kept forever) ---------------------
mkdir -p "$GW_DIR" "$BUILD"; chmod 700 "$GW_DIR"
SNI="${REALITY_SNI:-}"
[[ -z "$SNI" && -f "$STATE" ]] && SNI="$(sed -n 's/^REALITY_SNI=//p' "$STATE")"
if [[ -z "$SNI" ]]; then
  log "Testing camouflage sites for the fastest handshake..."
  SNI="$(pick_reality_target)"
fi
log "Reality camouflage site: $SNI"
secret_args=(secrets --file "$STATE" --reality-sni "$SNI")
((AWG_OK)) && secret_args+=(--awg)
python3 "$GW_PY" "${secret_args[@]}"

CRT="$GW_DIR/hy2.crt"; KEY="$GW_DIR/hy2.key"
if [[ ! -f "$CRT" ]] || ! openssl x509 -in "$CRT" -noout -text | grep -q "DNS:$HY2_SNI"; then
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -keyout "$KEY" -out "$CRT" -days 3650 \
    -subj "/CN=$HY2_SNI" -addext "subjectAltName=DNS:$HY2_SNI" 2>/dev/null
  chmod 600 "$KEY"
fi

# ---------- 4. kernel tuning ---------------------------------------------------
log "Tuning the kernel for throughput and low latency..."
cat > /etc/sysctl.d/99-ghostwire.conf <<EOF
# BBR + fair queueing: full speed on long, lossy paths (Egypt <-> Europe)
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
# Big buffers for a high bandwidth x delay path; room for QUIC bursts
net.core.rmem_max = 33554432
net.core.wmem_max = 33554432
net.ipv4.tcp_rmem = 4096 131072 33554432
net.ipv4.tcp_wmem = 4096 65536 33554432
net.core.netdev_max_backlog = 16384
# Keep latency low under load and fast after pauses
net.ipv4.tcp_notsent_lowat = 16384
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_mtu_probing = 1
# Many concurrent connections
net.core.somaxconn = 4096
net.ipv4.ip_local_port_range = 10240 65535
# Never use the port-hopping range for outgoing connections
net.ipv4.ip_local_reserved_ports = ${HOP_RANGE/:/-}
# Router role for AmneziaWG clients
net.ipv4.ip_forward = 1
net.ipv6.conf.all.forwarding = 1
EOF
sysctl --system >/dev/null

# ---------- 5. build + validate every config before touching live services -----
log "Building configs..."
python3 "$GW_PY" build --file "$STATE" --ip "$PUBLIC_IP" --wan-if "$WAN_IF" \
  --cert "$CRT" --key "$KEY" --hy2-sni "$HY2_SNI" --hop-range "$HOP_RANGE" \
  --out-dir "$BUILD" --down "$GW_DOWN" --up "$GW_UP"
sing-box check -c "$BUILD/server-singbox.json" || die "server config failed validation (nothing was changed)"
for p in ghostwire-mobile ghostwire-linux; do
  sing-box check -c "$BUILD/$p.json" || die "$p.json failed validation (nothing was changed)"
done
log "All configs validated by sing-box."

# ---------- 6. firewall + port hopping -----------------------------------------
log "Configuring firewall and port hopping..."
((AWG_OK)) && systemctl stop awg-quick@awg0 2>/dev/null || true   # save rules without AWG's runtime ones
open_port() {
  iptables -C INPUT -p "$1" --dport "$2" -j ACCEPT 2>/dev/null || iptables -I INPUT 1 -p "$1" --dport "$2" -j ACCEPT
}
open_port tcp 443
open_port udp 443
iptables -t nat -C PREROUTING -i "$WAN_IF" -p udp --dport "$HOP_RANGE" -j REDIRECT --to-ports 443 2>/dev/null \
  || iptables -t nat -A PREROUTING -i "$WAN_IF" -p udp --dport "$HOP_RANGE" -j REDIRECT --to-ports 443
if ((AWG_OK)); then
  AWG_PORT="$(sed -n 's/^AWG_PORT=//p' "$STATE")"
  open_port udp "$AWG_PORT"
fi
netfilter-persistent save >/dev/null 2>&1 || iptables-save > /etc/iptables/rules.v4

# ---------- 7. go live ---------------------------------------------------------
install -m 600 "$BUILD/server-singbox.json" /etc/sing-box/config.json
install -D -m 755 "$SCRIPT_DIR/ghostwire-sync.py" "$SYNC_PY"
# Keep every app's account across re-installs.
[[ -f "$GW_DIR/users.json" ]] && python3 "$SYNC_PY" --apply --reload-cmd none
systemctl enable sing-box >/dev/null 2>&1
systemctl restart sing-box

# Automatic access for apps: the sync agent keeps ready accounts and talks to your
# access service (outbound HTTPS only, no new port).
if [[ -n "${ACCESS_URL:-}" && -n "${SYNC_TOKEN:-}" ]]; then
  install -m 600 /dev/null "$SYNC_ENV"
  printf 'ACCESS_URL=%s\nSYNC_TOKEN=%s\n' "$ACCESS_URL" "$SYNC_TOKEN" > "$SYNC_ENV"
fi
if [[ -f "$SYNC_ENV" ]]; then
  cat > /etc/systemd/system/ghostwire-sync.service <<UNIT
[Unit]
Description=Ghostwire sync agent (automatic access for apps)
After=network-online.target sing-box.service
Wants=network-online.target

[Service]
ExecStart=/usr/bin/python3 $SYNC_PY
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT
  systemctl daemon-reload
  systemctl enable ghostwire-sync >/dev/null 2>&1
  systemctl restart ghostwire-sync
fi
if ((AWG_OK)); then
  install -d -m 700 /etc/amnezia/amneziawg
  install -m 600 "$BUILD/awg0.conf" /etc/amnezia/amneziawg/awg0.conf
  systemctl enable awg-quick@awg0 >/dev/null 2>&1
  systemctl restart awg-quick@awg0
fi

# ---------- 8. hand over client files ------------------------------------------
TARGET_USER="${SUDO_USER:-root}"
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
KEYS_DIR="$TARGET_HOME/ghostwire-keys"
install -d -m 700 -o "$TARGET_USER" "$KEYS_DIR"
for f in ghostwire-mobile.json ghostwire-linux.json ghostwire-awg.conf ghostwire-key.txt; do
  [[ -f "$BUILD/$f" ]] && install -m 600 -o "$TARGET_USER" "$BUILD/$f" "$KEYS_DIR/$f"
done

echo
systemctl is-active --quiet sing-box && log "Smart path (Reality + Hysteria2): running" \
  || warn "sing-box is NOT running: journalctl -u sing-box -n 50"
if [[ -f "$SYNC_ENV" ]]; then
  sleep 3
  systemctl is-active --quiet ghostwire-sync && log "Automatic app access: running (journalctl -u ghostwire-sync)" \
    || warn "Sync agent is NOT running: journalctl -u ghostwire-sync -n 50"
fi
if ((AWG_OK)); then
  systemctl is-active --quiet awg-quick@awg0 && log "Kernel path (AmneziaWG, UDP $AWG_PORT): running" \
    || warn "AmneziaWG is NOT running: journalctl -u awg-quick@awg0 -n 50"
  echo; echo "AmneziaWG QR (scan in the AmneziaVPN app):"
  qrencode -t ansiutf8 < "$KEYS_DIR/ghostwire-awg.conf"
fi
echo
log "Your client files are in $KEYS_DIR. Copy them to your laptop with:"
echo "    scp -r $TARGET_USER@$PUBLIC_IP:ghostwire-keys ~/"
[[ "$GW_DOWN" != "0" ]] && log "Turbo mode ON: down $GW_DOWN / up $GW_UP Mbps"
ports="TCP 443, UDP 443, UDP ${HOP_RANGE/:/-}"
((AWG_OK)) && ports+=", UDP $AWG_PORT"
warn "Provider cloud firewall? Allow: $ports"
warn "These files are your keys. Never post or share them."
