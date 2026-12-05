#!/usr/bin/env python3
"""
Ghostwire speed doctor: a FAIR speed test of every Ghostwire path.

  sudo python3 client/speedtest.py          (run it with the VPN OFF)

Each path (Hysteria2, Turbo, Reality) runs as its own private sing-box on a
local port, so your normal internet is never touched. Every test downloads the
SAME file from the SAME server near your Ghostwire server, once directly and
once through each path. Then it:
  * shows which path is fastest on THIS network, as a % of your direct speed
  * writes Turbo profiles tuned to your measured line speed, if Turbo helps
  * writes Reality-first profiles, if your network slows down UDP
  * says exactly what failed and why, if something does

Uses roughly 150-300 MB of data. Needs: sing-box, curl.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import socket
import statistics
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from urllib.parse import urlsplit

# Fixed-location test files, nearest to the Ghostwire server (Stockholm) first.
# Never a CDN: a CDN would answer the direct test from Egypt and the VPN test
# from Europe, which is exactly the unfair fast.com comparison. The first file
# that answers is used for EVERY test.
TARGETS = [
    "https://sto.lg.speedypage.com/100MB.test",          # Stockholm, same city as the server
    "https://hel1-speed.hetzner.com/100MB.bin",          # Helsinki
    "https://fsn1-speed.hetzner.com/100MB.bin",          # Falkenstein, Germany
    "https://nbg1-speed.hetzner.com/100MB.bin",          # Nuremberg, Germany
    "http://speedtest.fra1.de.leaseweb.net/100mb.bin",   # Frankfurt (plain HTTP: last resort)
    "http://speedtest.ams1.nl.leaseweb.net/100mb.bin",   # Amsterdam (plain HTTP: last resort)
]
UPLOAD_URL = "https://speed.cloudflare.com/__up"        # your line's upload (nearest Cloudflare)
# Secure DNS by IP address, only used if the laptop's own DNS doesn't answer.
DOH = ["https://1.1.1.1/dns-query", "https://8.8.8.8/dns-query"]

WHY = {   # curl exit code -> plain English
    6: "DNS lookup failed",
    7: "couldn't connect",
    28: "timed out (blocked or very slow)",
    35: "secure connection failed (blocked?)",
    52: "server sent nothing back",
    56: "connection was cut (blocked?)",
    60: "certificate not trusted (wrong clock, or HTTPS interception)",
    97: "the VPN path couldn't reach it",
}
DNS_FAILED = WHY[6]
# Ask for the first KB only; if a server ignores that, stop right after the headers.
PEEK = ["-r", "0-1023", "--max-filesize", "1048576"]


def curl(args: list[str], proxy: int | None = None, timeout: float = 8,
         extra: list[str] | None = None) -> tuple[int, str, str]:
    """Runs curl; returns (exit code, -w output, last error line)."""
    cmd = ["curl", "-sS", "-o", "/dev/null", "--max-time", str(timeout), *(extra or [])]
    if proxy:
        cmd += ["--socks5-hostname", f"127.0.0.1:{proxy}"]
    try:
        res = subprocess.run(cmd + args, capture_output=True, text=True, timeout=timeout + 15)
    except subprocess.TimeoutExpired:
        return 28, "", ""
    err = res.stderr.strip().splitlines()
    return res.returncode, res.stdout.strip(), err[-1] if err else ""


def peek(url: str, proxy: int | None = None, extra: list[str] | None = None,
         timeout: float = 8) -> tuple[bool, float, str]:
    """One tiny request: (worked, seconds to first byte not counting DNS, why it failed)."""
    rc, out, err = curl([*PEEK, "-w", "%{http_code} %{time_namelookup} %{time_starttransfer}", url],
                        proxy, timeout, extra)
    code, dns, ttfb = (out.split() + ["", "", ""])[:3]
    if rc in (0, 63) and code in ("200", "206"):
        return True, max(float(ttfb or 0) - float(dns or 0), 0.0), ""
    if rc in (0, 63):
        return False, 0.0, f"server answered HTTP {code}"
    return False, 0.0, WHY.get(rc) or err.removeprefix("curl: ") or f"curl error {rc}"


def latency_ms(url: str, proxy: int | None = None, extra: list[str] | None = None) -> float | None:
    """Median time to first byte: what 'the page starts loading' feels like."""
    samples = [t * 1000 for ok, t, _ in (peek(url, proxy, extra) for _ in range(5)) if ok]
    return statistics.median(samples) if samples else None


def download_mbps(url: str, proxy: int | None, seconds: int, streams: int,
                  extra: list[str] | None = None) -> float:
    """Several parallel downloads (like a browser or speedtest.net) for a fixed time.
    Counts only the time data was flowing, so connection setup doesn't skew it."""
    cmd = ["curl", "-s", "-o", "/dev/null", "--max-time", str(seconds),
           "-w", "%{size_download} %{time_starttransfer} %{time_total}", *(extra or [])]
    if proxy:
        cmd += ["--socks5-hostname", f"127.0.0.1:{proxy}"]
    procs = [subprocess.Popen(cmd + [url], stdout=subprocess.PIPE, text=True) for _ in range(streams)]
    total = 0.0
    for p in procs:
        size, start, end = ((p.communicate()[0] or "").split() + ["0", "0", "0"])[:3]
        if float(size) > 0:
            total += float(size) * 8 / 1e6 / max(float(end) - float(start), 0.05)
    return total


def upload_mbps(budget: float, extra: list[str] | None = None) -> float | None:
    """Your line's upload: bigger and bigger uploads to the nearest Cloudflare server
    until one takes a few seconds. Only finished uploads count: a cut-off one reads
    too high, because data still waiting inside the laptop counts as 'sent'."""
    speed, spent = None, 0.0
    with tempfile.TemporaryDirectory() as tmp:
        for mb in (1, 4, 16, 48):
            if spent >= budget:
                break
            path = os.path.join(tmp, "up.bin")
            with open(path, "wb") as f:
                f.write(os.urandom(mb * 1024 * 1024))
            rc, out, _ = curl(["-X", "POST", "-H", "Content-Type: application/octet-stream",
                               "--data-binary", f"@{path}",
                               "-w", "%{http_code} %{size_upload} %{time_total}", UPLOAD_URL],
                              None, max(budget - spent, 3) + 2, extra)
            code, size, took = (out.split() + ["", "", ""])[:3]
            if rc != 0 or not code.startswith("2") or not float(took or 0):
                break
            spent += float(took)
            speed = float(size) * 8 / 1e6 / float(took)
            if float(took) >= 4:
                break
    return speed


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class PathProxy:
    """One Ghostwire path running as a private local proxy (no TUN, no root, no routing changes)."""

    def __init__(self, name: str, outbound: dict, workdir: str):
        self.name, self.port, self.why = name, free_port(), ""
        cfg = {
            "log": {"level": "error", "timestamp": False},
            "inbounds": [{"type": "mixed", "tag": "in", "listen": "127.0.0.1", "listen_port": self.port}],
            "outbounds": [dict(outbound, tag="path")],
        }
        self.path = os.path.join(workdir, f"{name}.json")
        with open(self.path, "w") as f:
            json.dump(cfg, f)
        self.proc: subprocess.Popen | None = None

    def __enter__(self) -> "PathProxy":
        self.log = open(self.path + ".log", "w")
        self.proc = subprocess.Popen(["sing-box", "run", "-c", self.path],
                                     stdout=self.log, stderr=subprocess.STDOUT)
        return self

    def last_log(self) -> str:
        self.log.flush()
        try:
            with open(self.path + ".log") as f:
                lines = [re.sub(r"\x1b\[[0-9;]*m", "", ln).strip() for ln in f if ln.strip()]
        except OSError:
            return ""
        return lines[-1][-160:] if lines else ""

    def ready(self, url: str, wait: float = 20) -> bool:
        deadline = time.monotonic() + wait
        while time.monotonic() < deadline:
            if self.proc and self.proc.poll() is not None:
                self.why = f"sing-box stopped: {self.last_log() or 'no message'}"
                return False
            ok, _, why = peek(url, self.port, timeout=min(5, max(deadline - time.monotonic(), 1)))
            if ok:
                return True
            self.why = why
            time.sleep(0.5)
        if self.last_log():
            self.why += f" (sing-box: {self.last_log()})"
        return False

    def __exit__(self, *exc) -> None:
        if self.proc and self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(5)
            except subprocess.TimeoutExpired:
                self.proc.kill()
        self.log.close()


def pick_target() -> tuple[str | None, list[str], list[tuple[str, str]]]:
    """The nearest test file that answers directly, with the reason each one before it failed.
    If the laptop's own DNS is what fails (browsers often use their own secure DNS, which
    hides this), it retries with secure DNS so the test can still run."""
    with ThreadPoolExecutor(len(TARGETS)) as pool:
        answers = list(pool.map(peek, TARGETS))
    failed = []
    for url, (ok, _, why) in zip(TARGETS, answers):
        if ok:
            return url, [], failed
        failed.append((url, why))
    dns_failed = [url for url, why in failed if why == DNS_FAILED]
    for doh in DOH if dns_failed else []:
        extra = ["--doh-url", doh]
        with ThreadPoolExecutor(len(dns_failed)) as pool:
            answers = list(pool.map(lambda u: peek(u, extra=extra), dns_failed))
        for url, (ok, _, _) in zip(dns_failed, answers):
            if ok:
                return url, extra, failed
    return None, [], failed


def dns_servers() -> str:
    try:
        with open("/etc/resolv.conf") as f:
            found = [ln.split()[1] for ln in f if ln.startswith("nameserver") and len(ln.split()) > 1]
    except OSError:
        found = []
    return ", ".join(found) or "none set"


def give_back(path: str) -> None:
    """Files written under sudo belong to root; hand them back to you."""
    uid, gid = os.environ.get("SUDO_UID"), os.environ.get("SUDO_GID")
    if os.geteuid() == 0 and uid and gid:
        os.chown(path, int(uid), int(gid))


def check_config(path: str) -> bool:
    return subprocess.run(["sing-box", "check", "-c", path], capture_output=True).returncode == 0


def write_profiles(profile_path: str, suffix: str, down: int | None = None,
                   up: int | None = None, prefer: str | None = None) -> list[str]:
    """Copies of your profiles tuned for this network. Turbo is a CLIENT setting
    (your line speed); `prefer` makes one path the default instead of auto."""
    written = []
    folder = os.path.dirname(os.path.abspath(profile_path))
    for name in ("ghostwire-linux.json", "ghostwire-mobile.json"):
        src = os.path.join(folder, name)
        if not os.path.exists(src):
            continue
        with open(src) as f:
            p = json.load(f)
        for o in p["outbounds"]:
            if o.get("type") == "hysteria2" and down:
                o["down_mbps"] = down
                if up:
                    o["up_mbps"] = up
                else:
                    o.pop("up_mbps", None)
            if o.get("tag") == "proxy" and prefer:
                o["default"] = prefer
        dst = src.replace(".json", f"-{suffix}.json")
        fd = os.open(dst, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as f:
            json.dump(p, f, indent=2)
        if check_config(dst):
            give_back(dst)
            written.append(dst)
        else:
            os.unlink(dst)
    return written


def fmt(mbps: float | None, ms: float | None, base: float | None) -> str:
    if mbps is None:
        return "    failed"
    pct = f"{mbps / base * 100:4.0f}%" if base else "     "
    lat = f"{ms:5.0f} ms" if ms is not None else "    -   "
    return f"{mbps:7.1f} Mbps  {lat}  {pct}"


def main() -> None:
    home = os.path.expanduser(f"~{os.environ.get('SUDO_USER', '')}")
    ap = argparse.ArgumentParser(description="Ghostwire speed doctor")
    ap.add_argument("profile", nargs="?", default=os.path.join(home, "ghostwire-keys", "ghostwire-linux.json"))
    ap.add_argument("--seconds", type=int, default=10, help="length of each download test")
    ap.add_argument("--streams", type=int, default=4, help="parallel downloads per test")
    ap.add_argument("--target", help="test file URL (default: the nearest one that answers)")
    ap.add_argument("--direct-target", help="direct URL if it differs from --target (lab use)")
    ap.add_argument("--no-upload", action="store_true", help="skip the upload test")
    ap.add_argument("--skip-ip-check", action="store_true", help="don't check that the VPN is off")
    a = ap.parse_args()

    for tool in ("sing-box", "curl"):
        if not shutil.which(tool):
            sys.exit(f"'{tool}' is required (Arch: sudo pacman -S {tool})")
    if not os.path.exists(a.profile):
        sys.exit(f"Profile not found: {a.profile}\nCopy your keys first: scp -r ubuntu@YOUR_SERVER:ghostwire-keys ~/")
    with open(a.profile) as f:
        profile = json.load(f)
    outbounds = {o["tag"]: o for o in profile["outbounds"]}
    server_ip = outbounds["hysteria2"]["server"]

    if not a.skip_ip_check:
        if shutil.which("pgrep") and subprocess.run(["pgrep", "-x", "sing-box"],
                                                    capture_output=True).returncode == 0:
            sys.exit("Ghostwire is still running. Stop it (Ctrl+C in its terminal) and run this again.")
        my_ip = subprocess.run(["curl", "-4", "-s", "--max-time", "8", "https://ifconfig.me"],
                               capture_output=True, text=True).stdout.strip()
        if my_ip == server_ip:
            sys.exit("The VPN is ON (your IP is the server's). Turn it off and run this again.")

    direct_extra: list[str] = []
    target, direct_target = a.target, a.direct_target or a.target
    if not target:
        print("Looking for a test server near yours...", flush=True)
        target, direct_extra, failed = pick_target()
        direct_target = target
        if failed and target:
            print(f"  (skipped {len(failed)} that didn't answer: "
                  + ", ".join(f"{urlsplit(u).hostname} - {why}" for u, why in failed) + ")")
        if direct_extra:
            print(f"Note: your laptop's own DNS ({dns_servers()}) didn't answer, so this test uses")
            print(f"      secure DNS ({direct_extra[1]}). Your browser probably has its own secure DNS")
            print("      turned on, which hides this; other apps on this laptop may fail to connect.")
        if not target:
            print("Couldn't reach any test server directly:")
            for url, why in failed:
                print(f"  {urlsplit(url).hostname:<36}{why}")
            if any(why == DNS_FAILED for _, why in failed):
                print(f"Your laptop's DNS servers: {dns_servers()} (secure DNS didn't answer either).")
            print("Measuring through Ghostwire only: no direct baseline, so no % and no Turbo.\n")
            target = TARGETS[0]   # through the tunnel the SERVER fetches it, so it may still work
    print(f"Test file: {target}")
    print(f"Each test: {a.streams} parallel downloads for {a.seconds} s\n")

    results: dict[str, tuple[float | None, float | None]] = {}
    direct = None
    if direct_target:
        print("  measuring: direct (no VPN)...", flush=True)
        direct = download_mbps(direct_target, None, a.seconds, a.streams, direct_extra) or None
        results["Direct (no VPN)"] = (direct, latency_ms(direct_target, None, direct_extra))
    if not a.no_upload:
        print("  measuring: your upload...", flush=True)
    up = None if a.no_upload else upload_mbps(a.seconds, direct_extra)
    turbo_down = max(1, int(direct * 0.9)) if direct else None
    turbo_up = max(1, int(up * 0.9)) if up else None

    normal = {k: v for k, v in outbounds["hysteria2"].items() if k not in ("down_mbps", "up_mbps")}
    paths = [("Hysteria2", normal), ("Reality", outbounds["reality"])]
    if turbo_down:
        turbo = dict(normal, down_mbps=turbo_down)
        if turbo_up:
            turbo["up_mbps"] = turbo_up
        paths.insert(1, (f"Turbo ({turbo_down}/{turbo_up or 'auto'})", turbo))

    problems = []
    with tempfile.TemporaryDirectory() as work:
        for name, ob in paths:
            print(f"  measuring: {name}...", flush=True)
            with PathProxy(name.split()[0].lower(), ob, work) as px:
                if not px.ready(target):
                    results[name] = (None, None)
                    problems.append(f"{name.split()[0]} failed: {px.why}")
                    continue
                results[name] = (download_mbps(target, px.port, a.seconds, a.streams),
                                 latency_ms(target, px.port))

    print(f"\n{'Path':<26}{'Download':>12}  {'Latency':>8}  {'vs direct':>9}")
    for name, (mbps, ms) in results.items():
        print(f"{name:<26}{fmt(mbps, ms, direct if name != 'Direct (no VPN)' else None)}")
    if up:
        print(f"{'Upload (your line)':<26}{up:7.1f} Mbps")
    for p in problems:
        print(f"  ! {p}")

    # ---- verdict ------------------------------------------------------------
    vpn = {k: v[0] for k, v in results.items() if k != "Direct (no VPN)" and v[0]}
    print()
    if not vpn:
        print("No Ghostwire path worked. Is the server running? (ssh in, then: sudo systemctl status sing-box)")
        return
    best = max(vpn, key=vpn.get)
    if not direct:
        print(f"Fastest path here: {best} at {vpn[best]:.1f} Mbps.")
    else:
        share = vpn[best] / direct * 100
        print(f"Fastest path here: {best} at {share:.0f}% of your direct speed to the same server.")
        if share > 110:
            print("-> Ghostwire is FASTER than your direct connection: your ISP likely slows")
            print("   some international traffic, and the tunnel avoids it.")
        elif share >= 90:
            print("-> Ghostwire costs you almost nothing. Your international route is the limit.")
        else:
            print(f"-> The tunnel costs you {100 - share:.0f}% on this network. Check the Turbo and")
            print("   Reality notes below; if neither helps, the server may be the limit.")
    hy = results.get("Hysteria2", (None,))[0]
    tu = next((v[0] for k, v in results.items() if k.startswith("Turbo")), None)
    if hy and tu and tu > hy * 1.1:
        files = write_profiles(a.profile, "turbo", down=turbo_down, up=turbo_up)
        print(f"-> Turbo is {tu / hy * 100 - 100:.0f}% faster than normal Hysteria2 on this network.")
        for f in files:
            print(f"   wrote {f}")
        print("   Use the -turbo profile on this network (laptop: sudo sing-box run -c ...-linux-turbo.json).")
    elif tu:
        print("-> Turbo doesn't help on this network. Keep the normal profile.")
    re_ = results.get("Reality", (None,))[0]
    if hy and re_ and re_ > hy * 1.2:
        print("-> Reality beats Hysteria2 here: UDP is probably throttled on this network.")
        print("   Auto-switch picks by latency, so it may still choose Hysteria2. Wrote")
        print("   Reality-first profiles (you can still switch paths in the app):")
        for f in write_profiles(a.profile, "reality", prefer="reality"):
            print(f"   wrote {f}")
    rmem = int(open("/proc/sys/net/core/rmem_max").read()) if os.path.exists("/proc/sys/net/core/rmem_max") else 0
    if os.geteuid() != 0 and rmem < 7_500_000:
        print("Note: your kernel's UDP buffer is small, which can make Hysteria2 read lower here.")
        print("      For the most accurate result: sudo bash client/tune-linux.sh, then run this again.")


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit("\nStopped.")
