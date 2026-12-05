# Speed

## Why it's fast

| What slows VPNs down | Ghostwire |
|---|---|
| Shared, overloaded servers | Your own server |
| Packet loss on mobile and Wi-Fi | Hysteria2 (QUIC) recovers without stalling; optional Turbo; BBR on the server |
| ISP throttling of VPN traffic | Reality looks like HTTPS to a real site; Salamander scrambles UDP; port hopping every 30 s |
| A protocol gets blocked | Both routes are tested every 20 s while in use; the fastest working one is used |
| Slow first load of each site | DNS through the tunnel with caching, IPv4 only so apps never wait on IPv6 |
| Slow connection setup | The installer measures camouflage sites from your server and picks the fastest |
| Kernel/userspace overhead | nftables fast path on Linux; AmneziaWG runs inside the kernel |

## Measure fairly

Don't judge with fast.com: without the VPN it tests against a Netflix server inside your
country, with the VPN against one near your server, so it compares two different routes.

The **speed doctor** downloads the same file from the same server near yours, directly and
through each route:
```bash
sudo python3 client/speedtest.py              # VPN off; uses ~/ghostwire-keys/ghostwire-linux.json
sudo python3 client/speedtest.py --streams 1  # one download, like a single video or file
```
It picks the nearest test server that answers (Stockholm first), explains any failure
(DNS, blocked, timed out), and switches to secure DNS if your laptop's own DNS is broken.

It also writes tuned profiles next to your keys when they help:
- `ghostwire-*-turbo.json`: Turbo calibrated to your measured line speed
- `ghostwire-*-reality.json`: Reality first, for networks that throttle UDP

What we learned on an Egyptian home line: with one download, Ghostwire reached 97–99 % of
the direct speed. With four parallel downloads, direct was faster, because the ISP caps
each connection and Hysteria2 carries everything in one connection. Multi-connection
Hysteria2 is on the roadmap.

## Turbo

Turbo (Hysteria2 "Brutal") sends at a fixed rate and ignores packet loss. Set right, it is
much faster on lossy links; set above what your route can carry, it makes things worse.
Let the speed doctor measure it rather than guessing.

## Tune your Linux laptop

```bash
sudo bash client/tune-linux.sh          # undo: sudo bash client/tune-linux.sh --undo
```
Larger UDP buffers for Hysteria2 and BBR for TCP. Survives reboots.
