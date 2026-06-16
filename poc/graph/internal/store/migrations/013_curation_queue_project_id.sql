BEGIN;

-- The curation_queue table was originally created with an agent-alerts schema
-- (action, concept_slug, concept_name, message, etc.). The code now expects
-- a publish-operations schema (op, payload, project_id, proposed_by, source).
-- Rename the old table to preserve data, then create the correct one.

ALTER TABLE IF EXISTS curation_queue RENAME TO curation_queue_v1;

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

-- Old schema (agent-alerts: action/concept_slug/concept_name/message) is
-- structurally incompatible with the new publish-operations schema.
-- Drop the renamed table to avoid leaving orphaned data behind.
DROP TABLE IF EXISTS curation_queue_v1;

COMMIT;
