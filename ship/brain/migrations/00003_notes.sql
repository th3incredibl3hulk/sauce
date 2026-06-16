-- +goose Up
-- [Brain-owned / user content] notes
-- author_id is an opaque string from Bird (user id or rodauth-oauth client id).
-- Brain does not validate it.
CREATE TABLE notes (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  project_id   UUID NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  type         TEXT NOT NULL DEFAULT 'ce:Note',
  title        TEXT NOT NULL,
  body         TEXT NOT NULL,
  frontmatter  JSONB NOT NULL DEFAULT '{}',
  author_type  TEXT NOT NULL DEFAULT 'ce:HumanAuthor',
  author_id    TEXT,
  aliases      TEXT[] NOT NULL DEFAULT '{}',
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX ON notes(project_id);
CREATE INDEX ON notes USING GIN(to_tsvector('english', title || ' ' || body));

-- +goose Down
DROP TABLE IF EXISTS notes;
