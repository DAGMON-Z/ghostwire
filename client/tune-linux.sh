#!/usr/bin/env bash
# =============================================================================
#  Ghostwire client tuning for Linux laptops (run once; survives reboots)
#
#    sudo bash client/tune-linux.sh          apply
#    sudo bash client/tune-linux.sh --undo   remove and restore Linux defaults
#
#  1. Bigger UDP buffers: QUIC (Hysteria2) receives data in bursts; the default
#     ~208 KB buffer can overflow at high speed on long routes, and every
#     overflow looks like packet loss, so Hysteria2 slows down.
#  2. BBR + fq: faster TCP on long or lossy paths (Egypt <-> Europe, WiFi).
#     Speeds up your uploads and the Reality path, VPN on or off.
# =============================================================================
set -euo pipefail
CONF=/etc/sysctl.d/99-ghostwire-client.conf
MOD=/etc/modules-load.d/ghostwire-bbr.conf

[[ $EUID -eq 0 ]] || { echo "Run with sudo: sudo bash client/tune-linux.sh"; exit 1; }

set_key() {  # key value : apply now, skipping keys this kernel doesn't have
  if sysctl -q -w "$1=$2" 2>/dev/null; then return 0; fi
  echo "  (skipped $1: not supported by this kernel)"
}

if [[ "${1:-}" == "--undo" ]]; then
  rm -f "$CONF" "$MOD"
  set_key net.core.rmem_max 212992
  set_key net.core.wmem_max 212992
  set_key net.core.default_qdisc fq_codel
  set_key net.ipv4.tcp_congestion_control cubic
  echo "Removed. Linux defaults restored."
  exit 0
fi

settings=("net.core.rmem_max 16777216" "net.core.wmem_max 16777216")
modprobe tcp_bbr 2>/dev/null || true
if grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control; then
  echo tcp_bbr > "$MOD"
  settings+=("net.core.default_qdisc fq" "net.ipv4.tcp_congestion_control bbr")
else
  echo "Note: this kernel has no BBR module; applying the UDP buffer fix only."
fi

echo "# Ghostwire client tuning (remove with: sudo bash client/tune-linux.sh --undo)" > "$CONF"
for kv in "${settings[@]}"; do
  read -r key value <<<"$kv"
  echo "$key = $value" >> "$CONF"     # persists across reboots
  set_key "$key" "$value"             # applies right now
done

echo "Applied:"
printf '  UDP receive buffer max : %s bytes\n' "$(sysctl -n net.core.rmem_max)"
printf '  TCP congestion control : %s\n' "$(sysctl -n net.ipv4.tcp_congestion_control)"
echo "Undo any time with: sudo bash client/tune-linux.sh --undo"
