CREATE EXTENSION IF NOT EXISTS vector;

CREATE TABLE IF NOT EXISTS nodes (
    slug        TEXT PRIMARY KEY,
    type        TEXT NOT NULL,
    properties  JSONB NOT NULL DEFAULT '{}'
);

CREATE TABLE IF NOT EXISTS edges (
    id                  SERIAL PRIMARY KEY,
    from_slug           TEXT NOT NULL REFERENCES nodes(slug) ON DELETE CASCADE,
    to_slug             TEXT NOT NULL REFERENCES nodes(slug) ON DELETE CASCADE,
    type                TEXT NOT NULL,
    direction_affinity  TEXT NOT NULL DEFAULT '',
    properties          JSONB NOT NULL DEFAULT '{}'
);

CREATE INDEX IF NOT EXISTS idx_edges_from ON edges(from_slug);
CREATE INDEX IF NOT EXISTS idx_edges_to ON edges(to_slug);

CREATE TABLE IF NOT EXISTS actions (
    id              SERIAL PRIMARY KEY,
    concept_slug    TEXT NOT NULL REFERENCES nodes(slug) ON DELETE CASCADE,
    name            TEXT NOT NULL,
    title           TEXT NOT NULL DEFAULT '',
    kind            TEXT NOT NULL DEFAULT '',
    target          TEXT NOT NULL DEFAULT '',
    visibility      TEXT[] NOT NULL DEFAULT '{}',
    fields          JSONB NOT NULL DEFAULT '[]',
    UNIQUE(concept_slug, name)
);

CREATE INDEX IF NOT EXISTS idx_actions_concept ON actions(concept_slug);

CREATE TABLE IF NOT EXISTS vectors (
    id              SERIAL PRIMARY KEY,
    slug            TEXT NOT NULL,
    chunk_index     INT NOT NULL DEFAULT 0,
    source          TEXT NOT NULL DEFAULT 'concept',
    name            TEXT NOT NULL DEFAULT '',
    description     TEXT NOT NULL DEFAULT '',
    embedding       vector(768),
    UNIQUE(slug, chunk_index)
);

CREATE INDEX IF NOT EXISTS idx_vectors_slug ON vectors(slug);
