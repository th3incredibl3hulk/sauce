BEGIN;

-- Add index on facts.concept_slug for fast lookups by concept.
CREATE INDEX IF NOT EXISTS idx_facts_concept_slug ON facts(concept_slug);

COMMIT;
