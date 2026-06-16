-- Projects: scoped subsets of the graph for specific use cases.
CREATE TABLE IF NOT EXISTS projects (
    id          TEXT PRIMARY KEY,
    domain_slug TEXT NOT NULL REFERENCES nodes(slug),
    name        TEXT NOT NULL,
    description TEXT NOT NULL DEFAULT '',
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_projects_domain ON projects(domain_slug);

-- Scope nodes to projects. NULL = domain-level (always visible).
ALTER TABLE nodes ADD COLUMN IF NOT EXISTS project_id TEXT REFERENCES projects(id);
CREATE INDEX IF NOT EXISTS idx_nodes_project ON nodes(project_id);

-- Curation queue: pending ontology mutations awaiting review.
CREATE TABLE IF NOT EXISTS curation_queue (
    id          SERIAL PRIMARY KEY,
    project_id  TEXT REFERENCES projects(id),
    op          TEXT NOT NULL,
    payload     JSONB NOT NULL,
    status      TEXT NOT NULL DEFAULT 'pending',
    proposed_by TEXT NOT NULL DEFAULT '',
    proposed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    reviewed_by TEXT NOT NULL DEFAULT '',
    reviewed_at TIMESTAMPTZ,
    review_note TEXT NOT NULL DEFAULT '',
    source      TEXT NOT NULL DEFAULT 'manual'
);

CREATE INDEX IF NOT EXISTS idx_curation_status ON curation_queue(status);
CREATE INDEX IF NOT EXISTS idx_curation_project ON curation_queue(project_id);
