-- Store ontology configuration per project so the API can format
-- search/traverse output according to the use case's schema.
ALTER TABLE projects ADD COLUMN IF NOT EXISTS ontology_config JSONB NOT NULL DEFAULT '{}';
