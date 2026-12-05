#!/usr/bin/env bash
# Ghostwire installer for any Linux: Arch, Ubuntu/Debian, Fedora, openSUSE, ...
#   sudo bash install.sh              install or update
#   sudo bash install.sh --uninstall  remove (your access key stays in ~/.config)
#   sudo GHOSTWIRE_ACCESS_URL=https://... bash install.sh   set the access service
set -euo pipefail

say()  { printf '\033[1;36m[ghostwire]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[ghostwire]\033[0m %s\n' "$*"; }
[[ $EUID -eq 0 ]] || { echo "Run it with sudo: sudo bash install.sh"; exit 1; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEST=/opt/ghostwire
DESKTOP=/usr/share/applications/ghostwire.desktop
ICON=/usr/share/icons/hicolor/256x256/apps/ghostwire.png
TUN_RULE=/etc/udev/rules.d/60-ghostwire-tun.rules

if [[ "${1:-}" == "--uninstall" ]]; then
  pkill -x ghostwire 2>/dev/null || true
  rm -f "$DEST/ghostwire" "$DEST/ghostwire-core" "$DEST/access-url.txt" /usr/local/bin/ghostwire "$DESKTOP" "$ICON" "$TUN_RULE"
  rmdir "$DEST" 2>/dev/null || true
  say "Ghostwire removed."
  exit 0
fi

# ---- what the app needs: the WebKitGTK window library and setcap ----------------
have_webkit() { ldconfig -p 2>/dev/null | grep -q 'libwebkit2gtk-4.1.so.0'; }
if ! have_webkit || ! command -v setcap >/dev/null; then
  say "Installing what Ghostwire needs (WebKitGTK, setcap)..."
  if command -v pacman >/dev/null; then
    pacman -S --needed --noconfirm webkit2gtk-4.1 gtk3 libcap
  elif command -v apt-get >/dev/null; then
    apt-get update -q && apt-get install -y libwebkit2gtk-4.1-0 libgtk-3-0 libcap2-bin
  elif command -v dnf >/dev/null; then
    dnf install -y webkit2gtk4.1 gtk3 libcap
  elif command -v zypper >/dev/null; then
    zypper --non-interactive install libwebkit2gtk-4_1-0 libgtk-3-0 libcap-progs
  else
    warn "Unknown package manager: install WebKitGTK 4.1 and setcap (libcap) yourself, then run this again."
    exit 1
  fi
fi

# ---- files -------------------------------------------------------------------------
pkill -x ghostwire 2>/dev/null && sleep 1 || true   # updating: close the running app first
install -d "$DEST"
install -m 755 "$HERE/ghostwire" "$DEST/ghostwire"
install -m 755 "$HERE/ghostwire-core" "$DEST/ghostwire-core"
ln -sf "$DEST/ghostwire" /usr/local/bin/ghostwire
# Where the app gets its access automatically on first launch.
URL="${GHOSTWIRE_ACCESS_URL:-}"
[[ -z "$URL" && -f "$HERE/access-url.txt" ]] && URL="$(head -1 "$HERE/access-url.txt")"
[[ -n "$URL" ]] && echo "$URL" > "$DEST/access-url.txt" && chmod 644 "$DEST/access-url.txt"
install -Dm644 "$HERE/ghostwire.png" "$ICON"
install -Dm644 "$HERE/ghostwire.desktop" "$DESKTOP"

# ---- permission: only the engine may set up the VPN; the app itself runs as you ----
setcap cap_net_admin,cap_net_raw,cap_net_bind_service+ep "$DEST/ghostwire-core"
getcap "$DEST/ghostwire-core" | grep -q cap_net_admin \
  || { warn "Couldn't give the engine network permission (is /opt mounted nosuid?)."; exit 1; }

# The VPN device must be usable by the engine. Most distros already allow this.
[[ -e /dev/net/tun ]] || modprobe tun 2>/dev/null || true
if [[ "$(stat -c %a /dev/net/tun 2>/dev/null)" != "666" ]]; then
  mkdir -p "$(dirname "$TUN_RULE")" && echo 'KERNEL=="tun", MODE="0666"' > "$TUN_RULE" || true
  chmod 666 /dev/net/tun 2>/dev/null || true
fi

command -v gtk-update-icon-cache >/dev/null && gtk-update-icon-cache -q /usr/share/icons/hicolor 2>/dev/null || true
command -v update-desktop-database >/dev/null && update-desktop-database -q 2>/dev/null || true

# An older Ghostwire set up by hand would fight the app for the network.
if systemctl is-active --quiet ghostwire.service 2>/dev/null; then
  warn "Your old Ghostwire service is running. Turn it off so the app can work:"
  warn "  sudo systemctl disable --now ghostwire"
fi

say "Installed. Open Ghostwire from your app menu, or run: ghostwire"
