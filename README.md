<div align="center">

<img src="app/ui/logo.svg" width="96" alt="Ghostwire logo">

# Ghostwire

**The fastest free VPN, built for privacy.**
Full speed, even on networks that throttle and block VPNs. No account, no ads, no trackers.

[![CI](https://github.com/DAGMON-Z/ghostwire/actions/workflows/ci.yml/badge.svg)](https://github.com/DAGMON-Z/ghostwire/actions/workflows/ci.yml)
[![Build apps](https://github.com/DAGMON-Z/ghostwire/actions/workflows/release.yml/badge.svg)](https://github.com/DAGMON-Z/ghostwire/actions/workflows/release.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![Platforms](https://img.shields.io/badge/platforms-Windows%20%7C%20Linux%20%7C%20Android%20%7C%20iOS%20%7C%20macOS-informational)

<img src="docs/images/first-launch.png" width="560" alt="Ghostwire app: not connected, then connected">

</div>

## Why Ghostwire

Free VPNs are slow, track you, or get blocked. Ghostwire is fast, collects nothing that
identifies you, and switches between two modern protocols by itself, so it stays fast on
bad networks and keeps working when one is blocked.

- **Open it and press the button.** No sign-up, no sign-in, no key to paste. Each device
  silently gets its own access on first launch.
- **Fast on bad networks.** Hysteria2 (QUIC) keeps going through packet loss that stalls
  normal VPNs: about **11× faster than no VPN** on a lossy mobile link in our lab.
- **Hard to block.** Reality makes traffic look like a normal visit to a major website;
  Salamander scrambles UDP and the port changes every 30 seconds.
- **Self-healing.** Both routes are health-checked while in use; if one is blocked, the app
  moves to the other in about 30 seconds without the user doing anything.
- **Private by design.** No account, email or name: a device is a random ID. No ads,
  analytics or trackers, no browsing logs. DNS lookups go through the encrypted tunnel, and
  while connected nothing can route around it. All code is public.
- **Costs almost nothing in speed.** On a real Egyptian home line, a single download through
  Ghostwire reached **97–99 %** of the speed without a VPN.

## Results

Measured with the included lab (simulated networks) and the speed doctor (real line, Egypt → Stockholm).

| Network | No VPN | Ghostwire (Hysteria2) | Ghostwire (Reality) |
|---|---|---|---|
| Fiber, 100 Mbps, no loss (lab) | 89.2 Mbps | 90.3 Mbps (101 %) | 88.0 Mbps |
| Mobile, 1 % loss (lab) | 3.1 Mbps | **36.2 Mbps** | 2.4 Mbps |
| Bad network, 4 % loss (lab) | 1.0 Mbps | **17.9 Mbps** | 1.1 Mbps |
| Real home line, single download | 28.1 Mbps | 27.2 Mbps (97 %) | 27.9 Mbps (99 %) |

UDP blocked mid-download (lab): switched to Reality automatically in **~34 s**.

## How it works

```mermaid
flowchart LR
    subgraph Device["Your device"]
        App["Ghostwire app<br/>(Tauri + sing-box)"]
    end
    subgraph Server["Your server"]
        SB["sing-box<br/>Hysteria2 · UDP 443 + port hopping<br/>Reality · TCP 443"]
        Sync["sync agent"]
    end
    Access["Access service<br/>(Cloudflare Worker + D1)"]
    Internet(("Internet"))

    App -- "first launch: random device id" --> Access
    Access -- "this device's own login" --> App
    App == "Fast route (Hysteria2)" ==> SB
    App -. "Stealth route (Reality)" .-> SB
    SB --> Internet
    Sync -- "every 10 s: ready logins, removals" --> Access
```

- **App** (Rust + [Tauri](https://tauri.app)): one window, one button, live speed and ping.
  It runs the [sing-box](https://sing-box.sagernet.org) engine with a config it builds for
  its own OS (for example the nftables fast path on Linux).
- **Server** (`server/`): one script sets up sing-box with both routes, kernel tuning (BBR),
  firewall and port hopping, and validates every config before going live.
- **Access service** (`access/`): a free Cloudflare Worker hands each new device its own
  login from a pool the server prepared in advance, so first launch is instant.
  No accounts, no personal data; IPs are only kept hashed, per day, for rate limiting.

Design details: [docs/architecture.md](docs/architecture.md).

## Get the app

The download website picks the right install for your device, including one-tap setup for
phones. Or download from [Releases](https://github.com/DAGMON-Z/ghostwire/releases):

| System | File | How |
|---|---|---|
| Windows 10/11 | `Ghostwire_x.y.z_x64-setup.exe` | Double-click and install. Windows may say "unknown publisher": **More info → Run anyway**. |
| Ubuntu, Debian, Mint | `Ghostwire_x.y.z_amd64.deb` | Double-click to install. |
| Fedora | `Ghostwire-x.y.z-1.x86_64.rpm` | Double-click to install. |
| Arch and any other Linux | `ghostwire-linux-x86_64.tar.gz` | `tar xzf ghostwire-linux-x86_64.tar.gz && sudo bash ghostwire/install.sh` |
| Android, iPhone, iPad, Mac | the free sing-box app | On the download website, tap **Add Ghostwire**: your phone gets its own profile in one tap. (iPhone and Mac: beta) |

Then open Ghostwire and press the button.

## Run your own

| Guide | What it covers |
|---|---|
| [Self-hosting](docs/self-hosting.md) | Server setup in one command, firewall, command-line use, Android |
| [Automatic access](docs/access-service.md) | Deploy the access service to Cloudflare (free), manage and remove users |
| [Speed](docs/speed.md) | Speed doctor, Turbo mode, tuning your laptop, how to measure fairly |
| [Testing lab](docs/testing-lab.md) | Test everything on one Linux laptop with simulated bad networks and censorship |
| [Building](docs/building.md) | Build the apps locally or with GitHub Actions |
| [Website](docs/website.md) | Put the download website online (Cloudflare Pages, free) |

## Project layout

```
app/        Desktop app: Rust (Tauri) backend, HTML/CSS/JS interface, Linux packaging
server/     Server installer, config generator, sync agent
access/     Access service (Cloudflare Worker + D1)
site/       Download website (static, no trackers)
client/     Speed doctor and Linux tuning
test/       Network lab (Linux namespaces, netem, simulated censorship)
docs/       Guides and design notes
```

## Responsible use

Ghostwire is a privacy and connectivity tool. VPN laws differ by country; check yours
before running a public service. Don't use it to harm others.
See [SECURITY.md](SECURITY.md) to report a vulnerability.

## License

[MIT](LICENSE) © 2026 Zeiad Kamal (DAGMON). Ghostwire ships the unmodified sing-box
engine, which is GPL-3.0; see [THIRD_PARTY.md](THIRD_PARTY.md).
