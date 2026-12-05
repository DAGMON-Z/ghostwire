#!/usr/bin/env python3
"""
Ghostwire config generator: one state file -> every server and client config,
so they can never drift out of sync.

  ghostwire.py secrets --file STATE [--awg] [--reality-sni DOMAIN]
      Create missing keys/parameters. Existing values are never changed, so
      re-running the installer keeps every device connected.

  ghostwire.py build --file STATE --ip IP --wan-if IFACE --cert CRT --key KEY
                     --out-dir DIR [--down MBPS --up MBPS]
      Write server configs and client profiles into DIR (validated before install).
"""
from __future__ import annotations

import argparse
import base64
import json
import os
import random
import secrets
import subprocess
import sys
import tempfile
import zlib

REALITY_PORT = 443
HY2_PORT = 443
TEST_URL = "https://www.gstatic.com/generate_204"
REMOTE_DNS = "https://1.1.1.1"   # looked up THROUGH the tunnel; never leaks to the local network
AWG_NET = "10.66.66"
AWG_MTU_BASE = 1380          # safe on Egyptian mobile paths; AWG data padding is subtracted
RNG = random.SystemRandom()  # cryptographic randomness for every parameter


def sh(*cmd: str, stdin: str | None = None) -> str:
    return subprocess.run(cmd, input=stdin, capture_output=True, text=True, check=True).stdout.strip()


# ---------------------------------------------------------------- state file
def load_state(path: str) -> dict[str, str]:
    state: dict[str, str] = {}
    if os.path.exists(path):
        with open(path) as f:
            for line in f:
                line = line.strip()
                if line and not line.startswith("#") and "=" in line:
                    key, value = line.split("=", 1)
                    state[key] = value
    return state


def write_private(path: str, text: str) -> None:
    """Atomic write, mode 0600: keys are never readable by others, not even briefly."""
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(os.path.abspath(path)))
    try:
        with os.fdopen(fd, "w") as f:
            f.write(text)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def save_state(path: str, state: dict[str, str]) -> None:
    write_private(path, "".join(f"{k}={v}\n" for k, v in state.items()))


# ------------------------------------------- AmneziaWG 2.0 obfuscation params
def awg_params() -> dict[str, str]:
    """Random per-server parameters, so no single DPI rule matches every Ghostwire server."""
    jmin = RNG.randint(40, 89)
    s1, s2 = RNG.randint(15, 150), RNG.randint(15, 150)
    while s1 + 56 == s2:                       # init and response must differ in size
        s2 = RNG.randint(15, 150)
    # Four non-overlapping header ranges: one random range in each quarter of
    # the allowed space, then shuffled so their order reveals nothing.
    lo, hi = 5, 2**31 - 1
    quarter = (hi - lo) // 4
    ranges = []
    for q in range(4):
        q_lo = lo + q * quarter
        width = RNG.randint(100_000, 10_000_000)
        start = RNG.randint(q_lo, q_lo + quarter - width - 1)
        ranges.append(f"{start}-{start + width}")
    RNG.shuffle(ranges)
    return {
        "AWG_PORT": str(RNG.randint(41000, 60000)),   # outside the Hysteria2 hop range
        "AWG_JC": str(RNG.randint(3, 6)),
        "AWG_JMIN": str(jmin),
        "AWG_JMAX": str(jmin + RNG.randint(50, 250)),
        "AWG_S1": str(s1), "AWG_S2": str(s2),
        "AWG_S3": str(RNG.randint(8, 55)), "AWG_S4": str(RNG.randint(4, 27)),
        "AWG_H1": ranges[0], "AWG_H2": ranges[1], "AWG_H3": ranges[2], "AWG_H4": ranges[3],
    }


def cmd_secrets(a: argparse.Namespace) -> None:
    s = load_state(a.file)

    def missing(*keys: str) -> bool:
        return any(k not in s for k in keys)

    if missing("USER_UUID"):
        s["USER_UUID"] = sh("sing-box", "generate", "uuid")
    if missing("REALITY_PRIV", "REALITY_PUB"):
        out = sh("sing-box", "generate", "reality-keypair")
        kv = dict(line.split(": ", 1) for line in out.splitlines() if ": " in line)
        s["REALITY_PRIV"], s["REALITY_PUB"] = kv["PrivateKey"], kv["PublicKey"]
    if missing("REALITY_SID"):
        s["REALITY_SID"] = secrets.token_hex(8)
    if missing("HY2_PASS"):
        s["HY2_PASS"] = secrets.token_hex(16)
    if missing("HY2_OBFS"):
        s["HY2_OBFS"] = secrets.token_hex(16)
    if a.reality_sni:
        s["REALITY_SNI"] = a.reality_sni
    if a.awg:
        for side in ("SERVER", "CLIENT"):
            if missing(f"AWG_{side}_PRIV", f"AWG_{side}_PUB"):
                priv = sh("awg", "genkey")
                s[f"AWG_{side}_PRIV"], s[f"AWG_{side}_PUB"] = priv, sh("awg", "pubkey", stdin=priv)
        if missing("AWG_PSK"):
            s["AWG_PSK"] = sh("awg", "genpsk")
        params = awg_params()
        if missing(*params):          # generated as one consistent set, never partially
            s.update(params)
    save_state(a.file, s)


# ------------------------------------------------------------ server configs
def server_config(s: dict[str, str], a: argparse.Namespace) -> dict:
    return {
        "log": {"level": "warn"},
        # Server-side DNS with cache: every client's lookups happen here, next to the sites.
        "dns": {"servers": [{"type": "local", "tag": "local"}]},
        "inbounds": [
            {
                "type": "vless", "tag": "reality-in", "listen": "::", "listen_port": REALITY_PORT,
                "users": [{"name": "user1", "uuid": s["USER_UUID"], "flow": "xtls-rprx-vision"}],
                "tls": {
                    "enabled": True,
                    "server_name": s["REALITY_SNI"],
                    "reality": {
                        "enabled": True,
                        "handshake": {"server": s["REALITY_SNI"], "server_port": 443},
                        "private_key": s["REALITY_PRIV"],
                        "short_id": [s["REALITY_SID"]],
                    },
                },
            },
            {
                "type": "hysteria2", "tag": "hy2-in", "listen": "::", "listen_port": HY2_PORT,
                "users": [{"name": "user1", "password": s["HY2_PASS"]}],
                "obfs": {"type": "salamander", "password": s["HY2_OBFS"]},
                "masquerade": f"https://{a.hy2_sni}",
                "tls": {"enabled": True, "alpn": ["h3"],
                        "certificate_path": a.cert, "key_path": a.key},
            },
        ],
        "outbounds": [{"type": "direct", "tag": "direct"}],
        "route": {"default_domain_resolver": {"server": "local", "strategy": "prefer_ipv4"}},
    }


def awg_common(s: dict[str, str]) -> str:
    keys = ("JC", "JMIN", "JMAX", "S1", "S2", "S3", "S4", "H1", "H2", "H3", "H4")
    names = {"JC": "Jc", "JMIN": "Jmin", "JMAX": "Jmax"}
    return "".join(f"{names.get(k, k)} = {s['AWG_' + k]}\n" for k in keys)


def awg_mtu(s: dict[str, str]) -> int:
    return AWG_MTU_BASE - int(s["AWG_S4"])


def awg_server_conf(s: dict[str, str], wan_if: str) -> str:
    nat = (f"iptables -t nat {{op}} POSTROUTING -s {AWG_NET}.0/24 -o {wan_if} -j MASQUERADE; "
           "iptables {op2} FORWARD -i %i -j ACCEPT; iptables {op2} FORWARD -o %i -j ACCEPT; "
           "iptables -t mangle {op} FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu")
    return (
        "[Interface]\n"
        f"PrivateKey = {s['AWG_SERVER_PRIV']}\n"
        f"Address = {AWG_NET}.1/24\n"
        f"ListenPort = {s['AWG_PORT']}\n"
        f"MTU = {awg_mtu(s)}\n"
        + awg_common(s)
        + f"PostUp = {nat.format(op='-A', op2='-I')}\n"
        + f"PostDown = {nat.format(op='-D', op2='-D')}\n\n"
        "[Peer]\n"
        f"PublicKey = {s['AWG_CLIENT_PUB']}\n"
        f"PresharedKey = {s['AWG_PSK']}\n"
        f"AllowedIPs = {AWG_NET}.2/32\n"
    )


# ------------------------------------------------------------ client configs
def dns_server(url: str) -> dict:
    """'https://1.1.1.1' -> DNS-over-HTTPS; 'udp://203.0.113.2' -> plain DNS (the lab)."""
    scheme, _, host = url.partition("://")
    return {"type": "udp" if scheme == "udp" else "https", "tag": "remote-dns", "server": host, "detour": "proxy"}


def client_profile(s: dict[str, str], a: argparse.Namespace, cert_pem: str, linux: bool) -> dict:
    hysteria2 = {
        "type": "hysteria2", "tag": "hysteria2", "server": a.ip,
        "server_ports": [a.hop_range], "hop_interval": "30s",   # port hopping
        "password": s["HY2_PASS"],
        "obfs": {"type": "salamander", "password": s["HY2_OBFS"]},
        # Pinned: trust ONLY this server's own certificate.
        "tls": {"enabled": True, "server_name": a.hy2_sni, "alpn": ["h3"],
                "certificate": cert_pem.strip().splitlines()},
    }
    if a.down and a.up:   # Turbo: full speed through packet loss (needs the REAL line speed)
        hysteria2["down_mbps"], hysteria2["up_mbps"] = a.down, a.up

    reality = {
        "type": "vless", "tag": "reality", "server": a.ip, "server_port": REALITY_PORT,
        "uuid": s["USER_UUID"], "flow": "xtls-rprx-vision", "packet_encoding": "xudp",
        "tls": {"enabled": True, "server_name": s["REALITY_SNI"],
                "utls": {"enabled": True, "fingerprint": "chrome"},
                "reality": {"enabled": True, "public_key": s["REALITY_PUB"],
                            "short_id": s["REALITY_SID"]}},
    }

    tun = {
        "type": "tun", "tag": "tun-in",
        "address": ["172.19.0.1/30", "fdfe:dcba:9876::1/126"],
        "mtu": 9000,               # packets end inside sing-box: bigger = fewer to process
        "auto_route": True,
        "strict_route": True,      # nothing can leak around the tunnel
    }
    if linux:
        tun["auto_redirect"] = True  # nftables fast path for TCP (Linux only)

    return {
        "log": {"level": "warn"},
        # Real addresses, looked up through the tunnel (IPv4 only: the server has no IPv6).
        # Not FakeIP: browsers treat FakeIP's 198.18.0.0/15 as "your local network" and
        # Chrome-based apps then ask for local-network permission on every site.
        "dns": {
            "servers": [dns_server(a.remote_dns), {"type": "local", "tag": "local-dns"}],
            "final": "remote-dns",
            "strategy": "ipv4_only",
        },
        "inbounds": [tun],
        "outbounds": [
            {"type": "selector", "tag": "proxy",
             "outbounds": ["auto", "hysteria2", "reality"], "default": "auto"},
            # Tests both paths every 20 s while in use (pauses when idle) and uses
            # the fastest one that works: a blocked path is replaced in ~20-30 s.
            {"type": "urltest", "tag": "auto", "outbounds": ["hysteria2", "reality"],
             "url": a.test_url, "interval": "20s", "tolerance": 80},
            hysteria2,
            reality,
            {"type": "direct", "tag": "direct"},
        ],
        "route": {
            "rules": [
                {"action": "sniff"},
                {"protocol": "dns", "action": "hijack-dns"},
                {"ip_is_private": True, "outbound": "direct"},   # home network stays local
                # Apps that resolved a REAL IPv6 address themselves (e.g. browser
                # secure DNS) are refused at once, so they fall back to IPv4 in
                # milliseconds instead of hanging on a server without IPv6.
                # (FakeIP connections carry the site NAME, so they never match.)
                {"ip_cidr": ["::/0"], "action": "reject"},
            ],
            "final": "proxy",                                    # everything else: tunnel
            "auto_detect_interface": True,
            "default_domain_resolver": "local-dns",
        },
        "experimental": {"cache_file": {"enabled": True}},
    }


def access_key(s: dict[str, str], a: argparse.Namespace, cert_pem: str) -> str:
    """Everything an app needs, in one pasteable line: gw1:<base64url(zlib(json))>.
    The apps build the right config for their own system from it."""
    data = {
        "v": 1, "ip": a.ip, "uuid": s["USER_UUID"],
        "pbk": s["REALITY_PUB"], "sid": s["REALITY_SID"], "sni": s["REALITY_SNI"],
        "hp": s["HY2_PASS"], "ho": s["HY2_OBFS"], "hs": a.hy2_sni, "hop": a.hop_range,
        "cert": cert_pem.strip(), "test": a.test_url,
    }
    if a.remote_dns != REMOTE_DNS:
        data["dns"] = a.remote_dns
    raw = zlib.compress(json.dumps(data, separators=(",", ":")).encode(), 9)
    return "gw1:" + base64.urlsafe_b64encode(raw).decode().rstrip("=")


def awg_client_conf(s: dict[str, str], ip: str) -> str:
    return (
        "[Interface]\n"
        f"PrivateKey = {s['AWG_CLIENT_PRIV']}\n"
        f"Address = {AWG_NET}.2/32\n"
        "DNS = 1.1.1.1\n"
        f"MTU = {awg_mtu(s)}\n"
        + awg_common(s)
        + "\n[Peer]\n"
        f"PublicKey = {s['AWG_SERVER_PUB']}\n"
        f"PresharedKey = {s['AWG_PSK']}\n"
        f"Endpoint = {ip}:{s['AWG_PORT']}\n"
        "AllowedIPs = 0.0.0.0/0, ::/0\n"
        "PersistentKeepalive = 25\n"
    )


def cmd_build(a: argparse.Namespace) -> None:
    s = load_state(a.file)
    needed = ("USER_UUID", "REALITY_PRIV", "REALITY_PUB", "REALITY_SID",
              "HY2_PASS", "HY2_OBFS", "REALITY_SNI")
    lacking = [k for k in needed if k not in s]
    if lacking:
        sys.exit(f"state file is missing: {', '.join(lacking)} (run 'secrets' first)")
    with open(a.cert) as f:
        cert_pem = f.read()

    os.makedirs(a.out_dir, exist_ok=True)
    out: dict[str, str] = {
        "server-singbox.json": json.dumps(server_config(s, a), indent=2),
        "ghostwire-mobile.json": json.dumps(client_profile(s, a, cert_pem, linux=False), indent=2),
        "ghostwire-linux.json": json.dumps(client_profile(s, a, cert_pem, linux=True), indent=2),
        "ghostwire-key.txt": access_key(s, a, cert_pem),   # paste this into the Ghostwire app
    }
    if "AWG_SERVER_PRIV" in s:
        out["awg0.conf"] = awg_server_conf(s, a.wan_if)
        out["ghostwire-awg.conf"] = awg_client_conf(s, a.ip)
    for name, text in out.items():
        write_private(os.path.join(a.out_dir, name), text.rstrip("\n") + "\n")
    print("built: " + ", ".join(out))


def main() -> None:
    p = argparse.ArgumentParser(description="Ghostwire config generator")
    sub = p.add_subparsers(dest="cmd", required=True)

    ps = sub.add_parser("secrets")
    ps.add_argument("--file", required=True)
    ps.add_argument("--awg", action="store_true")
    ps.add_argument("--reality-sni", default="")

    pb = sub.add_parser("build")
    pb.add_argument("--file", required=True)
    pb.add_argument("--ip", required=True)
    pb.add_argument("--wan-if", required=True)
    pb.add_argument("--cert", required=True)
    pb.add_argument("--key", required=True)
    pb.add_argument("--out-dir", required=True)
    pb.add_argument("--hy2-sni", default="www.bing.com")
    pb.add_argument("--hop-range", default="20000:40000")
    pb.add_argument("--down", type=int, default=0)
    pb.add_argument("--up", type=int, default=0)
    pb.add_argument("--test-url", default=TEST_URL, help="health-check URL for auto-switching")
    pb.add_argument("--remote-dns", default=REMOTE_DNS, help="DNS used through the tunnel (https://IP or udp://IP)")

    a = p.parse_args()
    cmd_secrets(a) if a.cmd == "secrets" else cmd_build(a)


if __name__ == "__main__":
    main()
