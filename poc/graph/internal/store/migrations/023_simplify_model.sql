-- Migrate to the simplified 3-type model:
--   Node types: EntityType, Entity, Evidence
--   Edge types: isA, hasEvidence, relatedTo, evidenceFrom

BEGIN;

-- ── Node type migration ──

-- Class -> EntityType
UPDATE nodes SET type = 'EntityType' WHERE type = 'Class';

-- Concept -> Entity (primary content nodes)
UPDATE nodes SET type = 'Entity' WHERE type = 'Concept';

-- Person -> Entity
UPDATE nodes SET type = 'Entity' WHERE type = 'Person';

-- Fact -> Evidence
UPDATE nodes SET type = 'Evidence' WHERE type = 'Fact';

-- Document -> Evidence (with evidence_type marker)
UPDATE nodes
SET type = 'Evidence',
    properties = properties || '{"evidence_type": "document"}'::jsonb
WHERE type = 'Document';

-- DocumentCluster -> EntityType (cluster summaries become type nodes)
UPDATE nodes SET type = 'EntityType' WHERE type = 'DocumentCluster';

-- ── Edge type migration ──

-- instanceOf -> isA
-- Drop duplicates first (unique index on from_slug, to_slug, type).
DELETE FROM edges
WHERE type = 'instanceOf'
  AND EXISTS (
    SELECT 1 FROM edges e2
    WHERE e2.from_slug = edges.from_slug
      AND e2.to_slug   = edges.to_slug
      AND e2.type      = 'isA'
  );
UPDATE edges SET type = 'isA' WHERE type = 'instanceOf';

-- hasFact -> hasEvidence
DELETE FROM edges
WHERE type = 'hasFact'
  AND EXISTS (
    SELECT 1 FROM edges e2
    WHERE e2.from_slug = edges.from_slug
      AND e2.to_slug   = edges.to_slug
      AND e2.type      = 'hasEvidence'
  );
UPDATE edges SET type = 'hasEvidence' WHERE type = 'hasFact';

-- sourceDocument -> evidenceFrom
DELETE FROM edges
WHERE type = 'sourceDocument'
  AND EXISTS (
    SELECT 1 FROM edges e2
    WHERE e2.from_slug = edges.from_slug
      AND e2.to_slug   = edges.to_slug
      AND e2.type      = 'evidenceFrom'
  );
UPDATE edges SET type = 'evidenceFrom' WHERE type = 'sourceDocument';

-- Collapse all relationship-like edges into relatedTo.
-- related, feedbackOn, derivedFrom, subConceptOf, broaderThan, etc.
DELETE FROM edges
WHERE type IN ('related', 'feedbackOn', 'derivedFrom', 'subConceptOf', 'broaderThan', 'narrowerThan', 'synonymOf', 'antonymOf', 'partOf', 'causes', 'precedes', 'contradicts', 'supports', 'implements', 'dependsOn', 'measures')
  AND EXISTS (
    SELECT 1 FROM edges e2
    WHERE e2.from_slug = edges.from_slug
      AND e2.to_slug   = edges.to_slug
      AND e2.type      = 'relatedTo'
  );
UPDATE edges SET type = 'relatedTo'
WHERE type IN ('related', 'feedbackOn', 'derivedFrom', 'subConceptOf', 'broaderThan', 'narrowerThan', 'synonymOf', 'antonymOf', 'partOf', 'causes', 'precedes', 'contradicts', 'supports', 'implements', 'dependsOn', 'measures');

-- Clean up direction_affinity column (no longer used).
-- Column may not exist in all installations, so use IF EXISTS.
ALTER TABLE edges DROP COLUMN IF EXISTS direction_affinity;

COMMIT;
