-- Centralized File Share D1 schema (single Master Admin Cloudflare account).
PRAGMA foreign_keys = ON;

CREATE TABLE IF NOT EXISTS users (
  id TEXT PRIMARY KEY,
  email TEXT UNIQUE NOT NULL,
  name TEXT NOT NULL DEFAULT '',
  phone TEXT NOT NULL DEFAULT '',
  salt TEXT NOT NULL,
  hash TEXT NOT NULL,
  role TEXT NOT NULL DEFAULT 'user',
  status TEXT NOT NULL DEFAULT 'pending',
  license_plan TEXT NOT NULL DEFAULT 'monthly',
  license_price INTEGER NOT NULL DEFAULT 0,
  license_expires_at INTEGER,
  daily_quota_bytes INTEGER NOT NULL DEFAULT 209715200,
  last_password_reset_at INTEGER,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  approved_at INTEGER
);
CREATE INDEX IF NOT EXISTS users_status_idx
  ON users(status, created_at);

CREATE TABLE IF NOT EXISTS app_settings (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL,
  updated_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS pricing_plans (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  duration_days INTEGER NOT NULL,
  price INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS user_devices (
  user_id TEXT NOT NULL,
  device_id TEXT NOT NULL,
  device_name TEXT NOT NULL DEFAULT '',
  platform TEXT NOT NULL DEFAULT '',
  ip_address TEXT NOT NULL DEFAULT '',
  local_ip TEXT NOT NULL DEFAULT '',
  network_type TEXT NOT NULL DEFAULT '',
  last_seen_at INTEGER NOT NULL,
  PRIMARY KEY(user_id, device_id)
);
CREATE INDEX IF NOT EXISTS user_devices_seen_idx
  ON user_devices(user_id, last_seen_at DESC);

CREATE TABLE IF NOT EXISTS password_resets (
  token TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  email TEXT NOT NULL,
  expires_at INTEGER NOT NULL,
  used_at INTEGER,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS password_resets_expiry
  ON password_resets(expires_at);

CREATE TABLE IF NOT EXISTS quota_usage (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  kind TEXT NOT NULL,
  bytes INTEGER NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS quota_usage_user_window
  ON quota_usage(user_id, created_at);

CREATE TABLE IF NOT EXISTS qr_codes (
  token TEXT PRIMARY KEY,
  user_id TEXT NOT NULL DEFAULT 'owner',
  active INTEGER NOT NULL DEFAULT 1,
  created_at INTEGER NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS one_active_qr_per_user
  ON qr_codes(user_id, active) WHERE active = 1;

CREATE TABLE IF NOT EXISTS guest_sessions (
  id TEXT PRIMARY KEY,
  qr TEXT NOT NULL REFERENCES qr_codes(token),
  guest_key TEXT NOT NULL,
  ip_hash TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  reserved_bytes INTEGER NOT NULL,
  expires_at INTEGER NOT NULL,
  completed INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS rolling_guest_quota
  ON guest_sessions(qr, guest_key, created_at);

CREATE TABLE IF NOT EXISTS uploads (
  id TEXT PRIMARY KEY,
  session_id TEXT NOT NULL REFERENCES guest_sessions(id) ON DELETE CASCADE,
  file_index INTEGER NOT NULL,
  name TEXT NOT NULL,
  size INTEGER NOT NULL,
  object_key TEXT NOT NULL UNIQUE,
  upload_id TEXT,
  completed INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL,
  UNIQUE(session_id, file_index)
);
CREATE INDEX IF NOT EXISTS completed_inbox
  ON uploads(completed, expires_at, created_at);
CREATE INDEX IF NOT EXISTS expired_uploads
  ON uploads(expires_at);

CREATE TABLE IF NOT EXISTS upload_parts (
  file_id TEXT NOT NULL REFERENCES uploads(id) ON DELETE CASCADE,
  part_number INTEGER NOT NULL,
  etag TEXT NOT NULL,
  PRIMARY KEY(file_id, part_number)
);

CREATE TABLE IF NOT EXISTS accounts (
  singleton INTEGER PRIMARY KEY CHECK(singleton=1),
  email TEXT UNIQUE NOT NULL,
  salt TEXT NOT NULL,
  hash TEXT NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS auth_attempts (
  id TEXT PRIMARY KEY,
  failures INTEGER NOT NULL,
  changed_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS auth_attempts_expiry ON auth_attempts(changed_at);

CREATE TABLE IF NOT EXISTS device_transfers (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL DEFAULT 'owner',
  sender_id TEXT NOT NULL,
  sender_name TEXT NOT NULL,
  name TEXT NOT NULL,
  size INTEGER NOT NULL CHECK(size>0 AND size<=209715200),
  object_key TEXT NOT NULL UNIQUE,
  upload_id TEXT,
  completed INTEGER NOT NULL DEFAULT 0,
  received_at INTEGER,
  received_by TEXT,
  created_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS device_transfers_inbox
  ON device_transfers(user_id, completed, expires_at, created_at);
CREATE TABLE IF NOT EXISTS device_transfer_parts (
  file_id TEXT NOT NULL REFERENCES device_transfers(id) ON DELETE CASCADE,
  part_number INTEGER NOT NULL,
  etag TEXT NOT NULL,
  PRIMARY KEY(file_id, part_number)
);
