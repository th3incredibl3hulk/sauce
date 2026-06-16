-- +goose Up
-- [Brain-owned / user content] projects
-- tenant_id is a Bird-minted opaque UUID handle. Bird owns the authoritative
-- tenants table in its own database. NO REFERENCES — see ADR-003.
CREATE TABLE projects (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL,
  name        TEXT NOT NULL,
  description TEXT,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX ON projects(tenant_id);

-- +goose Down
DROP TABLE IF EXISTS projects;
