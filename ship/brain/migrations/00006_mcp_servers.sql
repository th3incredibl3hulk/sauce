-- +goose Up
-- [Brain-owned / config] mcp_servers  (per-project activation + description)
-- Two rows per project: (server_id='admin', ...) and (server_id='explore', ...).
CREATE TABLE mcp_servers (
  project_id  UUID NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  server_id   TEXT NOT NULL,
  active      BOOLEAN NOT NULL DEFAULT false,
  description TEXT,
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (project_id, server_id)
);

-- +goose Down
DROP TABLE IF EXISTS mcp_servers;
