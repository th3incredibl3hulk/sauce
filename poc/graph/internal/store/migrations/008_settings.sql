BEGIN;

-- Settings: simple key-value store for system configuration (e.g. active project).
CREATE TABLE IF NOT EXISTS settings (
    key   TEXT PRIMARY KEY,
    value TEXT NOT NULL DEFAULT ''
);

-- Seed the active_project_id row (empty = no active project).
INSERT INTO settings (key, value) VALUES ('active_project_id', '')
ON CONFLICT (key) DO NOTHING;

COMMIT;
