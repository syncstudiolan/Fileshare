-- Centralized File Share D1 schema (single Master Admin Cloudflare account).
PRAGMA foreign_keys = ON;

CREATE TABLE IF NOT EXISTS users (
  id TEXT PRIMARY KEY,
  email TEXT UNIQUE NOT NULL,
  name TEXT NOT NULL DEFAULT '',
  salt TEXT NOT NULL,
  hash TEXT NOT NULL,
  role TEXT NOT NULL DEFAULT 'user',
  status TEXT NOT NULL DEFAULT 'pending',
  license_plan TEXT NOT NULL DEFAULT 'monthly',
  license_price INTEGER NOT NULL DEFAULT 0,
  license_expires_at INTEGER,
  daily_quota_bytes INTEGER NOT NULL DEFAULT 209715200,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  approved_at INTEGER
);
CREATE INDEX IF NOT EXISTS users_status_idx
  ON users(status, created_at);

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
