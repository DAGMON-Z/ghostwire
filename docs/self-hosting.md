# Self-hosting

You need a small Linux server (Ubuntu 22.04 or 24.04). A free-tier cloud instance is
enough for you and a few dozen friends; the closer it is to your users, the snappier it feels.

## 1. Open the firewall

In your provider's cloud firewall (for example an AWS security group), allow:

| Protocol | Ports | Used by |
|---|---|---|
| TCP | 22 | SSH (only from your own IP) |
| TCP | 443 | Reality |
| UDP | 443 | Hysteria2 |
| UDP | 20000-40000 | Hysteria2 port hopping |
| UDP | 41000-60000 | AmneziaWG (optional; the installer picks one port in this range) |

## 2. Install

From the project folder on your laptop:
```bash
scp -r server USER@SERVER_IP:
ssh USER@SERVER_IP 'sudo bash server/install.sh'
scp -r USER@SERVER_IP:ghostwire-keys ~/
```
The installer:
- installs sing-box (and AmneziaWG if it can), generates all keys once and keeps them;
- picks the fastest camouflage site for Reality as seen from your server;
- turns on BBR, larger network buffers and port hopping;
- checks every config with `sing-box check` before anything goes live.

Re-running it is safe: keys and every app's access are kept.

`~/ghostwire-keys/` then holds your own access:
- `ghostwire-key.txt`: one line (`gw1:...`) to paste into the app
- `ghostwire-linux.json`, `ghostwire-mobile.json`: profiles for the sing-box app or command line
- `ghostwire-awg.conf`: AmneziaWG profile (the installer also prints it as a QR code)

These are private keys. Never post or share them.

Options:
```bash
sudo REALITY_SNI=dl.google.com bash server/install.sh   # choose the camouflage site
sudo INSTALL_AWG=0 bash server/install.sh               # skip AmneziaWG
sudo GW_DOWN=80 GW_UP=20 bash server/install.sh         # Turbo in the generated profiles
```

## 3. Connect

- **App:** install it (see the README) and paste your `gw1:` key, or set up
  [automatic access](access-service.md) so nobody needs a key.
- **Command line (Linux):** `sudo sing-box run -c ~/ghostwire-keys/ghostwire-linux.json`
  (Ctrl+C to disconnect).
- **Android, for now:** the **sing-box** app → Profiles → New → import `ghostwire-mobile.json`;
  or **AmneziaVPN** 4.8.12.9+ → scan the QR code.

## Troubleshooting

| Symptom | Fix |
|---|---|
| Nothing connects | Check the cloud firewall ports above |
| Only Reality works | UDP is blocked or throttled on that network; Auto handles it |
| Sites with IPv6 fail | Fixed in the generated profiles (IPv6 is refused so apps fall back to IPv4 at once); update your keys |
| Logs | `journalctl -u sing-box -n 50` · `journalctl -u ghostwire-sync -n 50` · `journalctl -u awg-quick@awg0 -n 50` |
| Change camouflage site | `sudo REALITY_SNI=www.apple.com bash server/install.sh`, then copy the keys again |
