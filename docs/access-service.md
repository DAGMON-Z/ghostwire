# Automatic access

With the access service, people install the app and press the button: no sign-up,
no sign-in, no key. On first launch the app sends a random device id and gets its own
login back. Each device has a separate login, so you can turn one off without touching
anyone else.

```
app (first launch) --device id--> access service (Cloudflare, free) --login--> app
server sync agent  --every 10 s--> access service   (refills a pool of ready logins,
                                                     removes turned-off ones)
```

- **Instant:** the server keeps a pool of ready-made logins already loaded in sing-box,
  so a new device never waits for a reload.
- **No new ports:** the server only makes outbound calls to Cloudflare.
- **Private:** no accounts, emails or names. IPs are stored only as a salted hash, per
  day, to limit new devices per network (`MAX_PER_IP_PER_DAY`, default 30; mobile networks
  share IPs), and old days are deleted.
- **Capacity:** each server creates at most `MAX_ACCOUNTS` logins (default 150). When every
  server is full, new apps are told to try again later instead of everyone slowing down.
- **Safe ordering:** the sync agent uploads new logins only after sing-box has loaded them,
  so a login the service hands out always works.

## Set up (once)

Needs a free Cloudflare account and Node.js on your laptop.
```bash
bash access/deploy.sh
```
It logs in to Cloudflare in your browser, creates the database, deploys the service,
creates the server token (`access/.sync-token`, never committed), and prints the exact
commands for the next two steps:

1. **Connect your server:**
   ```bash
   ssh USER@SERVER_IP "sudo ACCESS_URL=https://... SYNC_TOKEN=$(cat access/.sync-token) bash server/install.sh"
   ```
2. **Point the apps at it:** set the repository variable `GHOSTWIRE_ACCESS_URL`
   (Settings → Secrets and variables → Actions → Variables) and rebuild. The address is
   built into the apps. For a local Linux install:
   `sudo GHOSTWIRE_ACCESS_URL=https://... bash ghostwire/install.sh`

Tip: Cloudflare names your `workers.dev` address after your account. Choose a neutral one
under **Workers & Pages → Subdomain → Change**, because every app contacts that address.

## Manage users

```bash
T=$(cat access/.sync-token); U=$(cat access/.access-url)
curl -s -H "authorization: Bearer $T" $U/v1/admin/stats
curl -s -H "authorization: Bearer $T" -X POST -d '{"device":"DEVICE_ID"}' $U/v1/admin/revoke
```
A removed device is cut off within about 10 seconds and told that its access was turned off.

Server settings live in `/etc/ghostwire/sync.env`:
`POOL_LOW` (20), `POOL_BATCH` (50), `MAX_ACCOUNTS` (150), `INTERVAL` (10 s).

## API

| Endpoint | Who | Purpose |
|---|---|---|
| `POST /v1/access` `{device}` | apps | This device's login (same login every time) |
| `GET /v1/profile/DEVICE.json` | sing-box apps (phones, Macs) | A ready sing-box profile for this device; the app re-downloads it hourly |
| `POST /v1/server/sync` | servers (token) | Upload ready logins, learn removals |
| `POST /v1/admin/revoke` `{device or id}` | you (token) | Turn a device off |
| `GET /v1/admin/stats` | you (token) | Users, pool and removals per server |
