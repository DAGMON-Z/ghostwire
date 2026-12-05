# Ghostwire

> A hidden wire under the censor's nose. Full-tunnel VPN built for Egyptian networks.

## Why it's fast

| What slows VPNs down | Ghostwire |
|---|---|
| Shared, overloaded servers | Your own server (e.g. OVH VPS-1, ~$5/month, France) |
| Packet loss on mobile/WiFi | Hysteria2 (QUIC) recovers without stalling; optional Turbo mode; BBR |
| ISP throttling of VPN traffic | Reality looks like HTTPS to a real site; Salamander scrambles UDP; port hopping every 30 s |
| A protocol gets blocked | Both paths tested every 20 s while in use; switches to the fastest working one automatically (lab: ~30 s) |
| Slow first load of each site | FakeIP DNS: instant local answer, real lookup on the server (cached for everyone) |
| Slow connection setup | Installer measures camouflage sites from your server and picks the fastest |
| Userspace overhead | Kernel path: AmneziaWG runs inside the Linux kernel; nftables fast path on Linux clients |

Two ways to connect:
- **Smart** (`ghostwire-mobile.json` / `ghostwire-linux.json`, sing-box app): auto-switching between Hysteria2 and Reality. Works on almost any network.
- **Kernel** (`ghostwire-awg.conf`, AmneziaVPN app): AmneziaWG 2.0. Lowest overhead, when UDP isn't blocked.

## Test it first (no server needed)

The lab runs the real server and client configs on your Linux laptop, inside three
isolated virtual networks (phone ↔ server ↔ internet), with Egyptian network
conditions simulated in between:
```bash
sudo pacman -S sing-box iproute2 iptables-nft python curl openssl
sudo bash test/lab.sh            # fiber / mobile / bad network + censorship test (~6 min)
sudo bash test/lab.sh --quick    # mobile conditions only (~2 min)
```
It reports speed and latency for no VPN vs Hysteria2 vs Turbo vs Reality (and
AmneziaWG if installed) as a % of your no-VPN speed, confirms port hopping, and
blocks UDP mid-use to time the automatic switch to Reality. `LAB_KEEP_LOGS=1`
keeps the logs. The lab cleans up everything it creates.

## Setup

**1. Server** (Ubuntu 22.04/24.04 VPS). From this folder on your laptop:
```bash
scp -r server USER@SERVER_IP:
ssh USER@SERVER_IP 'sudo bash server/install.sh'
scp -r USER@SERVER_IP:ghostwire-keys ~/
```
Every config is validated with `sing-box check` before anything goes live. Re-running is safe: keys are kept.

**2. Desktop app (Linux and Windows)**

Linux, any distro (Arch, Ubuntu, Fedora, openSUSE...):
```bash
tar xzf ghostwire-linux-x86_64.tar.gz
sudo bash ghostwire/install.sh          # once; installs what's missing; --uninstall removes it
```
Open **Ghostwire** from your app menu and paste the access key from
`~/ghostwire-keys/ghostwire-key.txt` (or open `ghostwire-linux.json` with "Open key file").
Ubuntu/Debian and Fedora can also use the `.deb` / `.rpm`.

Windows: download `Ghostwire_x.y.z_x64-setup.exe` from the GitHub build (below) and install.
It asks for admin when it starts, because creating a VPN needs it.

How the app works:
- One button. **Auto** picks the quickest working route and switches if one is blocked;
  **Fast** forces Hysteria2, **Stealth** forces Reality. Switching is live, no reconnect.
- Shows live speed, ping, the route in use and data used.
- Only the engine gets network permission (Linux: a file capability, set once by the
  installer); the window itself runs as you, never as root.
- Closing the app always turns the VPN off. If the app crashes, the next start cleans up
  (Windows ends the engine with the app automatically).
- Your key is stored in a file only you can read. The app builds the right connection
  settings for each system from it, identical to the server's tested profiles.

Building the apps: push this folder to GitHub, then **Actions → Build apps → Run workflow**.
It builds the Linux packages and the Windows installer. Pushing a tag like `v0.1.0`
also publishes them as a Release. Local Linux build: see `app/` (`npm ci && npx tauri build`).

**3. Command line (no app)**
```bash
sudo sing-box run -c ~/ghostwire-keys/ghostwire-linux.json   # Ctrl+C to disconnect
```

**4. Android**
- Smart: install the **sing-box** app → Profiles → New → import `ghostwire-mobile.json` → enable.
- Kernel: install **AmneziaVPN** (4.8.12.9 or newer) → scan the QR code printed by the installer.

## Automatic access (like any normal VPN app)

People just install the app and press the button: no sign-up, no sign-in, no key.
On first launch the app quietly asks your **access service** for its own login, sending
only a random device id. Each device gets a separate login, so you can turn one off
without touching anyone else.

```
app (first launch) --device id--> access service (Cloudflare, free) --login--> app
server sync agent  --every 10 s--> access service   (keeps a pool of ready logins,
                                                     removes turned-off ones)
```
- **Instant:** the server keeps a pool of ready-made logins already loaded in sing-box,
  so a new user never waits for anything.
- **No new ports:** your server only makes outbound calls to Cloudflare.
- **Private:** no accounts, emails or names. IPs are only stored hashed, per day, to stop
  one network from grabbing hundreds of logins, and old days are deleted.
- **Capacity limit:** each server makes at most `MAX_ACCOUNTS` logins (default 150; set in
  `/etc/ghostwire/sync.env`). When all servers are full, new apps are told to try later.

Set it up once (needs a free Cloudflare account, and Node.js on your laptop:
`sudo pacman -S nodejs npm`):
```bash
bash access/deploy.sh        # logs in to Cloudflare, creates the database, deploys,
                             # then prints the exact commands for your server and apps
```
Manage users with your token (`access/.sync-token`):
```bash
T=$(cat access/.sync-token); U=$(cat access/.access-url)
curl -s -H "authorization: Bearer $T" $U/v1/admin/stats
curl -s -H "authorization: Bearer $T" -X POST -d '{"device":"DEVICE_ID"}' $U/v1/admin/revoke
```
Invited people can still paste a key instead (menu → Use a different key).

## Make it faster on your network

**1. Tune your Linux laptop (once, reversible):** bigger UDP buffers for Hysteria2 and BBR for TCP.
```bash
sudo bash client/tune-linux.sh          # undo: sudo bash client/tune-linux.sh --undo
```

**2. Run the speed doctor (VPN off):** a fair test of every path against the same server near yours.
```bash
sudo python3 client/speedtest.py        # uses ~/ghostwire-keys/ghostwire-linux.json
```
It uses the nearest test server that answers (Stockholm first, same city as the server). If
something fails it says exactly why (DNS, blocked, timed out), and if your laptop's own DNS
is broken it switches to secure DNS so the test still runs.
It shows each path as a % of your direct speed, measures your line to calibrate **Turbo**,
tests Turbo, and writes tuned profiles next to your keys when they help:
- `ghostwire-*-turbo.json`: Hysteria2 at your measured line speed (keeps auto-switching)
- `ghostwire-*-reality.json`: Reality first, for networks that throttle UDP

Don't judge speed with fast.com: it measures to a Netflix cache inside Egypt
without the VPN, but to Netflix in Europe with it.

## Troubleshooting
| Symptom | Fix |
|---|---|
| Nothing connects | Provider cloud firewall: allow TCP 443, UDP 443, UDP 20000-40000 and the AmneziaWG port the installer prints |
| Only Reality works | UDP is blocked/throttled on that network. Auto-switch handles it |
| Logs | `journalctl -u sing-box -n 50` · `journalctl -u awg-quick@awg0 -n 50` |
| Change camouflage site | `sudo REALITY_SNI=dl.google.com bash server/install.sh`, then copy the keys again |

`ghostwire-keys/` contains your private keys. Never post or share it.
