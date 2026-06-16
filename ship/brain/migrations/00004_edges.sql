-- +goose Up
-- [Brain-owned / derived] edges  (ce:references, future relation types)
-- Built from wikilink resolution and explicit link creation.
CREATE TABLE edges (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  project_id  UUID NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  from_note   UUID NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
  to_note     UUID NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
  rel_type    TEXT NOT NULL DEFAULT 'ce:references',
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE(from_note, to_note, rel_type)
);
CREATE INDEX ON edges(project_id);
CREATE INDEX ON edges(from_note);

-- +goose Down
DROP TABLE IF EXISTS edges;
