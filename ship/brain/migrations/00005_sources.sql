-- +goose Up
-- [Brain-owned / user content] sources  (ce:Source)
CREATE TABLE sources (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  project_id  UUID NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  name        TEXT NOT NULL,
  uri         TEXT,
  source_type TEXT NOT NULL DEFAULT 'ce:Source',
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- +goose Down
DROP TABLE IF EXISTS sources;
