CREATE TABLE IF NOT EXISTS sessions (
  id TEXT PRIMARY KEY,
  state TEXT NOT NULL UNIQUE,
  app_state TEXT NOT NULL,
  challenge TEXT NOT NULL,
  stage TEXT NOT NULL,
  expires INTEGER NOT NULL,
  ticket TEXT UNIQUE,
  code TEXT
);
CREATE INDEX IF NOT EXISTS sessions_expiry ON sessions(expires);
