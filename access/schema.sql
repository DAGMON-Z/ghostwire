-- Ghostwire access service database (Cloudflare D1 = SQLite).
-- No personal data: a device is a random id made by the app; IPs are only kept
-- hashed, per day, for rate limiting, and old days are deleted.

CREATE TABLE IF NOT EXISTS servers (
  id      TEXT PRIMARY KEY,   -- the server's public IP
  info    TEXT NOT NULL,      -- JSON: everything a client needs except its own login
  seen    INTEGER NOT NULL    -- last check-in (unix seconds)
);

CREATE TABLE IF NOT EXISTS accounts (
  id       TEXT PRIMARY KEY,  -- account name on the server, e.g. u-1a2b3c4d5e6f
  server   TEXT NOT NULL,
  uuid     TEXT NOT NULL,     -- Reality login
  hp       TEXT NOT NULL,     -- Hysteria2 login
  device   TEXT UNIQUE,       -- NULL while it waits in the pool
  created  INTEGER NOT NULL,
  assigned INTEGER,
  revoked  INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS accounts_pool ON accounts (revoked, device, created);

CREATE TABLE IF NOT EXISTS ratelimit (
  key  TEXT PRIMARY KEY,      -- sha256(ip + secret) + day
  day  TEXT NOT NULL,
  n    INTEGER NOT NULL
);
