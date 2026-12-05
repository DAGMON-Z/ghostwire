#!/usr/bin/env bash
# The app builds its own sing-box config; it must match the server generator's tested
# profile exactly, from both a gw1: key and an old profile file.
#   bash test/config-parity.sh [path/to/ghostwire app binary]
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="${1:-$ROOT/app/src-tauri/target/release/ghostwire}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
G="$ROOT/server/ghostwire.py"
python3 "$G" secrets --file "$T/s.env" --reality-sni www.microsoft.com >/dev/null
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 \
  -keyout "$T/k.pem" -out "$T/c.pem" -subj /CN=www.bing.com 2>/dev/null
python3 "$G" build --file "$T/s.env" --ip 203.0.113.7 --wan-if eth0 --cert "$T/c.pem" \
  --key "$T/k.pem" --out-dir "$T/out" >/dev/null
"$APP" --headless "$(cat "$T/out/ghostwire-key.txt")" --print-config > "$T/from-key.json"
"$APP" --headless "$T/out/ghostwire-linux.json" --print-config > "$T/from-profile.json"
python3 - "$T" "$ROOT" <<'PY'
import json, sys
t = sys.argv[1]
want = json.load(open(f"{t}/out/ghostwire-linux.json"))
ok = True
for name in ("from-key", "from-profile"):
    got = json.load(open(f"{t}/{name}.json"))
    got["experimental"].pop("clash_api"); got["inbounds"][0].pop("interface_name"); got["log"].pop("timestamp")
    if not got["inbounds"][0]["address"][1:]:          # machine without IPv6
        want["inbounds"][0]["address"] = want["inbounds"][0]["address"][:1]
        want["dns"]["servers"][2].pop("inet6_range", None)
    same = got == want
    ok &= same
    print(f"{name}: {'identical to the server profile' if same else 'DIFFERENT'}")
# The access service's phone profile (JavaScript) vs the server's ghostwire-mobile.json
import base64, subprocess, zlib
body = open(f"{t}/out/ghostwire-key.txt").read().strip()[4:]
access = json.loads(zlib.decompress(base64.urlsafe_b64decode(body + "=" * (-len(body) % 4))))
root = sys.argv[2]
js = ("import {mobileProfile} from '" + root + "/access/src/profile.js';"
      "process.stdout.write(JSON.stringify(mobileProfile(JSON.parse(process.argv[1]))))")
got = json.loads(subprocess.run(["node", "--input-type=module", "-e", js, json.dumps(access)],
                                capture_output=True, text=True, check=True).stdout)
same = got == json.load(open(f"{t}/out/ghostwire-mobile.json"))
ok &= same
print(f"phone profile (access service): {'identical to the server profile' if same else 'DIFFERENT'}")
sys.exit(0 if ok else 1)
PY
