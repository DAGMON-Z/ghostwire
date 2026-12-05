#!/usr/bin/env bash
# Puts the download website on Cloudflare Pages (free).
#   bash site/deploy.sh                  (after bash access/deploy.sh; safe to re-run)
#   PROJECT=my-name bash site/deploy.sh  (choose the address: my-name.pages.dev)
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
say() { printf '\033[1;36m[site]\033[0m %s\n' "$*"; }
PROJECT="${PROJECT:-ghostwire}"

[[ -f "$ROOT/access/node_modules/wrangler/wrangler-dist/cli.js" ]] \
  || { echo "Run 'bash access/deploy.sh' first (it installs the Cloudflare tool and the access service)."; exit 1; }
ACCESS="$(cat "$ROOT/access/.access-url" 2>/dev/null || true)"
[[ -n "$ACCESS" ]] || { echo "No access service address yet: run 'bash access/deploy.sh' first."; exit 1; }
REPO="$(git -C "$ROOT" remote get-url origin 2>/dev/null | sed -E 's#^.*github\.com[:/]##; s#\.git$##' || true)"
[[ -n "$REPO" ]] || REPO="DAGMON-Z/ghostwire"

# The page reads these two addresses from config.js.
cat > "$HERE/config.js" <<EOF
// Written by site/deploy.sh. Where the page gets phone access and download links.
window.GHOSTWIRE = {
  access: "$ACCESS",
  repo: "$REPO",
};
EOF

# Upload only the website itself (not this script).
STAGE="$(mktemp -d)"
cp -r "$HERE"/. "$STAGE"/ && rm -f "$STAGE/deploy.sh"
cd "$ROOT/access"
npx wrangler pages project create "$PROJECT" --production-branch main >/dev/null 2>&1 || true
OUT="$(npx wrangler pages deploy "$STAGE" --project-name "$PROJECT" --branch main --commit-dirty=true 2>&1)" \
  || { echo "$OUT"; exit 1; }
URL="$(grep -oE 'https://[a-zA-Z0-9.-]+\.pages\.dev' <<<"$OUT" | tail -1)"
# Each upload gets its own https://<hash>.<project>.pages.dev; the site itself is <project>.pages.dev
SITE="$(sed -E 's#^https://[a-f0-9]{6,}\.#https://#' <<<"$URL")"
say "Website is live: ${SITE:-https://$PROJECT.pages.dev}"
say "Downloads come from https://github.com/$REPO/releases, phone access from $ACCESS"
