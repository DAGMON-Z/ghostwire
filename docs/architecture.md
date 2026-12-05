# Architecture

## Two routes, one decision

| | Hysteria2 ("Fast") | Reality ("Stealth") |
|---|---|---|
| Transport | QUIC over UDP 443 | TCP 443 |
| Strength | Speed through packet loss | Looks exactly like HTTPS to a big website |
| Disguise | Salamander obfuscation, masquerades as a web server, port hopping 20000-40000 every 30 s | A real TLS 1.3 handshake borrowed from the camouflage site; uTLS Chrome fingerprint; XTLS Vision |
| Trust | Server certificate pinned in the client | Reality public key + short id |

The client's **Auto** mode is a sing-box `urltest` group: it checks both routes every 20 s
while in use and uses the quickest working one. A selector lets the app force one route
live, without reconnecting.

## Client config

The app builds the sing-box config itself from an access record (`profile.rs`), so each OS
gets the right options. It mirrors `client_profile()` in `server/ghostwire.py`; a test
compares them.

- **TUN, full tunnel**, `strict_route` (nothing leaks around the tunnel), MTU 9000.
- **Linux:** `auto_redirect` (nftables fast path). IPv6 address only if the system has IPv6.
- **DNS:** real addresses, looked up with DNS-over-HTTPS through the tunnel, IPv4 only (the
  server has no IPv6). Not FakeIP: browsers classify FakeIP's 198.18.0.0/15 as the local
  network, so Chrome-based apps asked for local-network permission on every site.
- **IPv6:** connections to real IPv6 addresses are refused at once, so apps fall back to
  IPv4 instead of hanging (the server has no IPv6).
- **Local control API** on 127.0.0.1 with a random secret: live traffic, route in use, ping,
  live route switching.

## Access keys

`gw1:` + base64url(zlib(JSON)): server address, Reality public key / short id / camouflage
site, Hysteria2 password / obfuscation password / server name / hop range, the pinned
certificate and the health-check URL. The same key works on every app.

## Desktop app

- **Rust + Tauri v2**, interface in plain HTML/CSS/JS (no framework, no build step).
- **Privileges:** Linux: only the engine binary gets `cap_net_admin` (set once by the
  installer or the package); the window runs as the user, never as root. Windows: the app
  asks for admin once at start (creating the adapter needs it).
- **No VPN left behind:** closing the app stops the engine (SIGTERM first, so routes and
  firewall rules are removed). Logout or `kill` is handled the same way. After a crash, the
  next start finds and stops the leftover engine (pid file, checked against the process
  name). On Windows the engine is in a job object that Windows ends with the app.
- **Secrets on disk:** settings and the generated config are owner-only files (0600).

## Automatic access

See [access-service.md](access-service.md). The key ideas:
- devices are random ids, not people: no accounts, no personal data;
- a **pool** of logins is created on the server and loaded into sing-box *before* the
  service can hand them out, so first launch is instant and reloads are rare;
- the server only makes outbound calls, so no new port reveals it;
- assignment is atomic in SQLite (`UPDATE ... RETURNING`), so two devices can never get the
  same login.

## Server

`server/install.sh` is idempotent: secrets are generated once (`/etc/ghostwire/secrets.env`),
configs are rebuilt and validated with `sing-box check` before going live, and app logins
are re-applied after every re-install. Kernel tuning: BBR + fq, larger buffers,
`tcp_notsent_lowat`, reserved hop ports.
