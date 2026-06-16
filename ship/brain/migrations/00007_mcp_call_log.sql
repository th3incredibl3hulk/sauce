-- +goose Up
-- [Brain-owned / operational] mcp_call_log
-- principal is the Bird-forwarded X-Finch-Principal header value, opaque.
CREATE TABLE mcp_call_log (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  project_id  UUID NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  server_id   TEXT NOT NULL,
  tool_name   TEXT NOT NULL,
  input       JSONB NOT NULL DEFAULT '{}',
  output      JSONB,
  error       TEXT,
  principal   TEXT,
  duration_ms INT,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX ON mcp_call_log(project_id, created_at DESC);

-- +goose Down
DROP TABLE IF EXISTS mcp_call_log;
