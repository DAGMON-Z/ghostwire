#!/usr/bin/env python3
"""
Ghostwire sync agent: gives every app its own login, with zero waiting.

Runs on the server. Every few seconds it checks in with your access service
(an outbound HTTPS call; no port to open). It keeps a POOL of ready-made
accounts already loaded into sing-box, so when a new app asks the access
service for access, the login it gets works immediately. It also removes
accounts you revoked.

  ghostwire-sync.py            run forever (the systemd service does this)
  ghostwire-sync.py --apply    just re-load the saved accounts into sing-box (install.sh)
  ghostwire-sync.py --once     one check-in, then exit

Settings (/etc/ghostwire/sync.env): ACCESS_URL, SYNC_TOKEN, and optionally
POOL_LOW (20), POOL_BATCH (50), MAX_ACCOUNTS (150), INTERVAL (10 s).
"""
from __future__ import annotations

import argparse
import base64
import json
import os
import secrets
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import uuid
import zlib

USERS_FILE = "/etc/ghostwire/users.json"
SINGBOX_CONFIG = "/etc/sing-box/config.json"
KEY_FILE = "/etc/ghostwire/build/ghostwire-key.txt"
ENV_FILE = "/etc/ghostwire/sync.env"
PREFIX = "u-"          # accounts managed here; anything else (your own login) is never touched


def log(msg: str) -> None:
    print(f"[ghostwire-sync] {msg}", flush=True)


def read_env(path: str) -> dict[str, str]:
    env = {}
    if os.path.exists(path):
        for line in open(path):
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                env[k.strip()] = v.strip().strip('"')
    return env


def write_json(path: str, data: dict, mode: int = 0o600) -> None:
    """Atomic write: never leaves a half-written file behind."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path))
    with os.fdopen(fd, "w") as f:
        json.dump(data, f, indent=2)
    os.chmod(tmp, mode)
    os.replace(tmp, path)


def server_info(key_path: str) -> dict:
    """Everything a client needs except its own login, from the server's owner key."""
    body = open(key_path).read().strip().removeprefix("gw1:")
    data = json.loads(zlib.decompress(base64.urlsafe_b64decode(body + "=" * (-len(body) % 4))))
    for private in ("uuid", "hp", "v"):
        data.pop(private, None)
    return data


class Agent:
    def __init__(self, a: argparse.Namespace):
        self.a = a
        env = {**read_env(a.env), **os.environ}
        self.url = env.get("ACCESS_URL", "").rstrip("/")
        self.token = env.get("SYNC_TOKEN", "")
        self.low = int(env.get("POOL_LOW", 20))
        self.batch = int(env.get("POOL_BATCH", 50))
        self.max = int(env.get("MAX_ACCOUNTS", 150))
        self.interval = float(env.get("INTERVAL", 10))
        self.users = (json.load(open(a.users)) if os.path.exists(a.users)
                      else {"accounts": {}, "uploaded": []})

    # ---- sing-box config ------------------------------------------------------------
    def apply(self) -> bool:
        """Put exactly the current accounts into sing-box, validate, reload."""
        cfg = json.load(open(self.a.config))
        accts = self.users["accounts"]
        for inbound in cfg["inbounds"]:
            keep = [u for u in inbound.get("users", []) if not u.get("name", "").startswith(PREFIX)]
            if inbound["type"] == "vless":
                add = [{"name": i, "uuid": a["uuid"], "flow": "xtls-rprx-vision"} for i, a in accts.items()]
            elif inbound["type"] == "hysteria2":
                add = [{"name": i, "password": a["hp"]} for i, a in accts.items()]
            else:
                continue
            inbound["users"] = keep + add
        fd, tmp = tempfile.mkstemp(dir=os.path.dirname(self.a.config), suffix=".json")
        with os.fdopen(fd, "w") as f:
            json.dump(cfg, f, indent=2)
        os.chmod(tmp, 0o600)
        check = subprocess.run(["sing-box", "check", "-c", tmp], capture_output=True, text=True)
        if check.returncode != 0:
            os.unlink(tmp)
            log(f"new config failed validation, nothing changed: {check.stderr.strip()[-300:]}")
            return False
        os.replace(tmp, self.a.config)
        if self.a.reload_cmd != "none":
            subprocess.run(self.a.reload_cmd, shell=True, check=False)
        log(f"sing-box now has {len(accts)} app accounts")
        return True

    def save(self) -> None:
        write_json(self.a.users, self.users)

    # ---- access service ---------------------------------------------------------------
    def call(self, new: list[dict]) -> dict:
        info = server_info(self.a.key)
        data = json.dumps({"server": info["ip"], "info": info, "accounts": new}).encode()
        req = urllib.request.Request(f"{self.url}/v1/server/sync", data=data, method="POST", headers={
            "content-type": "application/json", "authorization": f"Bearer {self.token}",
            "user-agent": "ghostwire-sync/1"})
        with urllib.request.urlopen(req, timeout=15) as r:
            return json.load(r)

    def step(self) -> None:
        accts = self.users["accounts"]
        uploaded = set(self.users["uploaded"])
        pending = [{"id": i, **a} for i, a in accts.items() if i not in uploaded]
        reply = self.call(pending[:500])
        self.users["uploaded"] = sorted(uploaded | {p["id"] for p in pending[:500]})

        changed = False
        gone = [i for i in reply.get("revoked", []) if i in accts]
        for i in gone:
            del accts[i]
            changed = True
        if gone:
            log(f"removed {len(gone)} revoked account(s)")
            self.users["uploaded"] = [i for i in self.users["uploaded"] if i in accts]

        pool = reply.get("pool", 0)
        if pool < self.low and len(accts) < self.max:
            n = min(self.batch, self.max - len(accts))
            for _ in range(n):
                accts[PREFIX + secrets.token_hex(6)] = {"uuid": str(uuid.uuid4()), "hp": secrets.token_hex(16)}
            changed = True
            log(f"pool was {pool}: made {n} new ready accounts")
        elif pool < self.low:
            log(f"pool is {pool} and the server is at its limit ({self.max} accounts)")

        if changed:
            self.save()
            if self.apply():
                # Only now (live in sing-box) may the access service hand them out.
                self.step()
                return
        self.save()

    def run(self) -> None:
        if not self.url or not self.token:
            sys.exit(f"ACCESS_URL and SYNC_TOKEN are needed (in {self.a.env})")
        log(f"checking in with {self.url} every {self.interval:g} s")
        while True:
            try:
                self.step()
            except (urllib.error.URLError, OSError, ValueError) as e:
                log(f"check-in failed (will retry): {e}")
            if self.a.once:
                return
            time.sleep(self.interval)


def main() -> None:
    ap = argparse.ArgumentParser(description="Ghostwire sync agent")
    ap.add_argument("--apply", action="store_true", help="re-load saved accounts into sing-box and exit")
    ap.add_argument("--once", action="store_true", help="check in once and exit")
    ap.add_argument("--env", default=ENV_FILE)
    ap.add_argument("--users", default=USERS_FILE)
    ap.add_argument("--config", default=SINGBOX_CONFIG)
    ap.add_argument("--key", default=KEY_FILE)
    ap.add_argument("--reload-cmd", default="systemctl reload sing-box || systemctl restart sing-box",
                    help="how to make sing-box pick up the new config ('none' to skip)")
    a = ap.parse_args()
    agent = Agent(a)
    if a.apply:
        sys.exit(0 if agent.apply() else 1)
    agent.run()


if __name__ == "__main__":
    main()
