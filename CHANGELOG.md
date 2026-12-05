# Changelog

## 0.1.1 (2026-12-05)

- Fix: Chrome-based apps and browsers (Spotify, Discord, Chrome...) no longer ask for "access to
  devices on your local network" while connected. Ghostwire now looks up real addresses through
  the tunnel instead of FakeIP, whose 198.18.0.0/15 range browsers treat as the local network.
- DNS answers are IPv4 only (the servers have no IPv6), so apps never wait on IPv6.

- Download website: detects the device and offers the right install; one-tap phone setup through
  the sing-box app (Android, iPhone, iPad, Mac); QR code for phones; self-hosted fonts, no trackers.
- Access service: ready sing-box profiles for phones and Macs (`/v1/profile/DEVICE.json`), browser access (CORS).

## 0.1.0 (2026-12-05)

First release.

- Desktop app for Linux and Windows: one button, live speed and ping, Auto / Fast / Stealth routes switched live.
- Automatic access: no sign-up, no sign-in, no key; each device gets its own login on first launch.
- Access service on Cloudflare Workers + D1 with a pre-made login pool, rate limits and removal.
- Server installer: Hysteria2 (port hopping, Salamander) + Reality, BBR tuning, config validation, optional AmneziaWG.
- Speed doctor with fair same-server measurement, Turbo calibration and DNS fallback.
- Network lab with simulated loss, throttling and UDP blocking.
