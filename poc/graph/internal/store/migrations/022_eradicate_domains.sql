-- Migrate legacy Domain nodes and memberOf edges to the Class-based model.
-- Domain nodes become Class nodes; memberOf edges become instanceOf.

BEGIN;

-- Drop memberOf edges that would collide with an existing instanceOf edge
-- (unique index on (from_slug, to_slug, type) from migration 011).
DELETE FROM edges
WHERE type = 'memberOf'
  AND EXISTS (
    SELECT 1 FROM edges e2
    WHERE e2.from_slug = edges.from_slug
      AND e2.to_slug   = edges.to_slug
      AND e2.type      = 'instanceOf'
  );

-- Convert remaining memberOf edges to instanceOf.
UPDATE edges SET type = 'instanceOf' WHERE type = 'memberOf';

-- Convert Domain nodes to Class nodes.
UPDATE nodes SET type = 'Class' WHERE type = 'Domain';

COMMIT;
