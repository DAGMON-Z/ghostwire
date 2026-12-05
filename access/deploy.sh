#!/usr/bin/env bash
# Puts the Ghostwire access service on Cloudflare (free plan is enough).
#   bash access/deploy.sh        (run on your laptop; safe to run again to update)
# First time it opens your browser to log in to Cloudflare.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
say() { printf '\033[1;36m[access]\033[0m %s\n' "$*"; }

[[ -f node_modules/wrangler/wrangler-dist/cli.js ]] || npm install --no-audit --no-fund
[[ -f node_modules/wrangler/wrangler-dist/cli.js ]] || { echo "Installing the Cloudflare tool (wrangler) failed: see the errors above."; exit 1; }
npx wrangler whoami 2>/dev/null | grep -qi "associated with" || npx wrangler login

# 1. The database (created once; its id is saved into wrangler.toml)
if grep -q REPLACED_BY_DEPLOY_SH wrangler.toml; then
  say "Creating the database..."
  npx wrangler d1 create ghostwire-access >/dev/null 2>&1 || true
  ID="$(npx wrangler d1 list --json | python3 -c \
       'import json,sys; print(next(d["uuid"] for d in json.load(sys.stdin) if d["name"]=="ghostwire-access"))')"
  sed -i.bak "s/REPLACED_BY_DEPLOY_SH/$ID/" wrangler.toml && rm -f wrangler.toml.bak
fi
npx wrangler d1 execute ghostwire-access --remote --file schema.sql -y >/dev/null
say "Database ready."

# 2. The service itself
OUT="$(npx wrangler deploy 2>&1)" || { echo "$OUT"; exit 1; }
URL="$(grep -oE 'https://[a-zA-Z0-9.-]+\.workers\.dev' <<<"$OUT" | head -1)"
[[ -n "$URL" ]] || { echo "$OUT"; echo "Couldn't find the service address above."; exit 1; }
echo "$URL" > .access-url

# 3. The secret your servers use to check in (made once, kept in .sync-token)
if [[ ! -s .sync-token ]]; then
  (umask 077; openssl rand -hex 32 > .sync-token)
fi
npx wrangler secret put SYNC_TOKEN < .sync-token >/dev/null
say "Access service is live at $URL"

cat <<EOF

Next steps:
 1) Connect your server (from the ghostwire folder):
      scp -i ~/.ssh/ghostwire.pem -r server ubuntu@YOUR_SERVER_IP:
      ssh -i ~/.ssh/ghostwire.pem ubuntu@YOUR_SERVER_IP \\
        "sudo ACCESS_URL=$URL SYNC_TOKEN=\$(cat access/.sync-token) bash server/install.sh"

 2) Point the apps at it:
      Linux installer:  sudo GHOSTWIRE_ACCESS_URL=$URL bash ghostwire/install.sh
      GitHub builds:    repo Settings -> Secrets and variables -> Actions -> Variables ->
                        New variable  GHOSTWIRE_ACCESS_URL = $URL

The server token stays in access/.sync-token and is never printed. Keep it secret.
EOF
