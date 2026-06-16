BEGIN;

-- Deduplicate edges: keep the row with the lowest id for each (from_slug, to_slug, type).
DELETE FROM edges
WHERE id NOT IN (
  SELECT MIN(id)
  FROM edges
  GROUP BY from_slug, to_slug, type
);

-- Prevent future duplicates.
CREATE UNIQUE INDEX IF NOT EXISTS idx_edges_unique_triple
  ON edges (from_slug, to_slug, type);

-- Speed up edge type filtering (sourceDocument lookups, relatedTo queries).
CREATE INDEX IF NOT EXISTS idx_edges_type ON edges (type);

-- Speed up node type filtering (DocumentNodes, concept-only queries).
CREATE INDEX IF NOT EXISTS idx_nodes_type ON nodes (type);

-- Speed up project-scoped graph loads (BFF queries filter on project_id).
CREATE INDEX IF NOT EXISTS idx_nodes_project ON nodes (project_id)
  WHERE project_id IS NOT NULL;

COMMIT;
