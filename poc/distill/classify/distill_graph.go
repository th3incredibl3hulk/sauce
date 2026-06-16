package classify

import (
	"context"
	"fmt"
	"log/slog"
	"strings"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

// LoadEntitiesFromGraph loads all Entity nodes with graph topology signals:
// - evidence samples (capped at maxEvidence)
// - fact counts
// - degree centrality (total edge count)
// - top neighbor names (via relatedTo edges)
// All data is loaded in bulk SQL queries — no per-entity traversals.
func LoadEntitiesFromGraph(ctx context.Context, pool *pgxpool.Pool, maxEvidence int, projectID ...string) ([]EntitySummary, error) {
	start := time.Now()

	pid := ""
	if len(projectID) > 0 {
		pid = projectID[0]
	}

	q := `
		SELECT n.slug,
		       coalesce(n.properties->>'name', n.slug) as name,
		       coalesce(n.properties->>'entity_class', '') as entity_class
		FROM nodes n
		WHERE n.type = 'Entity'
		  AND coalesce(n.properties->>'status', '') != 'Irrelevant'
	`
	var rows interface {
		Next() bool
		Scan(...any) error
		Close()
		Err() error
	}
	var err error
	if pid != "" {
		rows, err = pool.Query(ctx, q+" AND n.project_id = $1 ORDER BY n.slug", pid)
	} else {
		rows, err = pool.Query(ctx, q+" ORDER BY n.slug")
	}
	if err != nil {
		return nil, fmt.Errorf("query entities: %w", err)
	}
	defer rows.Close()

	var entities []EntitySummary
	for rows.Next() {
		var e EntitySummary
		if err := rows.Scan(&e.Slug, &e.Name, &e.EntityClass); err != nil {
			return nil, err
		}
		entities = append(entities, e)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	slog.Info("distill: loaded entities", "count", len(entities), "elapsed", time.Since(start))

	slugSet := make(map[string]int, len(entities))
	for i, e := range entities {
		slugSet[e.Slug] = i
	}

	// Bulk-load evidence counts + degree centrality in one pass.
	statsRows, err := pool.Query(ctx, `
		SELECT slug,
		       coalesce(ev_count, 0) as evidence_count,
		       coalesce(deg, 0) as degree
		FROM (
			SELECT n.slug,
			       (SELECT count(*) FROM edges e WHERE e.from_slug = n.slug AND e.type = 'hasEvidence') as ev_count,
			       (SELECT count(*) FROM edges e WHERE e.from_slug = n.slug) as deg
			FROM nodes n
			WHERE n.type = 'Entity'
		) t
	`)
	if err == nil {
		defer statsRows.Close()
		for statsRows.Next() {
			var slug string
			var evCount, degree int
			if statsRows.Scan(&slug, &evCount, &degree) == nil {
				if idx, ok := slugSet[slug]; ok {
					entities[idx].FactCount = evCount
					entities[idx].Degree = degree
				}
			}
		}
	}

	// Bulk-load sampled evidence via ROW_NUMBER window.
	evRows, err := pool.Query(ctx, `
		WITH ranked AS (
			SELECT e.from_slug,
			       n.properties->>'statement' as statement,
			       ROW_NUMBER() OVER (PARTITION BY e.from_slug ORDER BY n.slug) as rn
			FROM edges e
			JOIN nodes n ON n.slug = e.to_slug
			WHERE e.type = 'hasEvidence'
			  AND n.properties->>'statement' IS NOT NULL
		)
		SELECT from_slug, statement
		FROM ranked
		WHERE rn <= $1
	`, maxEvidence)
	if err == nil {
		defer evRows.Close()
		evidenceMap := map[string][]string{}
		for evRows.Next() {
			var slug, stmt string
			if evRows.Scan(&slug, &stmt) == nil && stmt != "" {
				evidenceMap[slug] = append(evidenceMap[slug], stmt)
			}
		}
		for i := range entities {
			entities[i].Evidence = evidenceMap[entities[i].Slug]
		}
	}

	// Bulk-load top neighbors (relatedTo edges).
	const maxNeighbors = 5
	nRows, err := pool.Query(ctx, `
		WITH ranked_neighbors AS (
			SELECT e.from_slug,
			       coalesce(n.properties->>'name', e.to_slug) as neighbor_name,
			       ROW_NUMBER() OVER (PARTITION BY e.from_slug ORDER BY n.slug) as rn
			FROM edges e
			JOIN nodes n ON n.slug = e.to_slug AND n.type = 'Entity'
			WHERE e.type = 'relatedTo'
		)
		SELECT from_slug, neighbor_name
		FROM ranked_neighbors
		WHERE rn <= $1
	`, maxNeighbors)
	if err == nil {
		defer nRows.Close()
		neighborMap := map[string][]string{}
		for nRows.Next() {
			var slug, name string
			if nRows.Scan(&slug, &name) == nil && name != "" {
				neighborMap[slug] = append(neighborMap[slug], name)
			}
		}
		for i := range entities {
			entities[i].Neighbors = neighborMap[entities[i].Slug]
		}
	}

	slog.Info("distill: entities loaded with graph context", "count", len(entities), "elapsed", time.Since(start))
	return entities, nil
}

// ApplyDistillDecisions writes distill results to the graph:
// - Creates EntityType nodes for new types
// - Updates isA edges to point entities at their new types
// - Marks irrelevant entities with status=Irrelevant
func ApplyDistillDecisions(ctx context.Context, pool *pgxpool.Pool, decisions []DistillDecision, projectID ...string) (typesCreated, retyped, dropped int, err error) {
	pid := ""
	if len(projectID) > 0 {
		pid = projectID[0]
	}
	entityTypes := map[string]bool{}
	for _, dec := range decisions {
		if !strings.EqualFold(dec.EntityType, "irrelevant") {
			entityTypes[dec.EntityType] = true
		}
	}

	for typeName := range entityTypes {
		slug := "class:" + slugFromSubject(typeName)
		var err error
		if pid != "" {
			_, err = pool.Exec(ctx, `
				INSERT INTO nodes (slug, type, properties, project_id)
				VALUES ($1, 'EntityType', $2, $3)
				ON CONFLICT (slug) DO UPDATE SET properties = nodes.properties || EXCLUDED.properties, project_id = EXCLUDED.project_id
			`, slug, fmt.Sprintf(`{"name": %q, "status": "Certified"}`, typeName), pid)
		} else {
			_, err = pool.Exec(ctx, `
				INSERT INTO nodes (slug, type, properties)
				VALUES ($1, 'EntityType', $2)
				ON CONFLICT (slug) DO UPDATE SET properties = nodes.properties || $2
			`, slug, fmt.Sprintf(`{"name": %q, "status": "Certified"}`, typeName))
		}
		if err != nil {
			return typesCreated, retyped, dropped, fmt.Errorf("create entity type %s: %w", typeName, err)
		}
		typesCreated++
	}

	for _, dec := range decisions {
		if strings.EqualFold(dec.EntityType, "irrelevant") {
			_, e := pool.Exec(ctx, `
				UPDATE nodes SET properties = properties || '{"status": "Irrelevant"}'::jsonb
				WHERE slug = $1 AND type = 'Entity'
			`, dec.Slug)
			if e == nil {
				dropped++
			}
		} else {
			newTypeSlug := "class:" + slugFromSubject(dec.EntityType)
			pool.Exec(ctx, `DELETE FROM edges WHERE from_slug = $1 AND type = 'isA' AND to_slug LIKE 'class:%'`, dec.Slug)
			_, e := pool.Exec(ctx, `
				INSERT INTO edges (from_slug, to_slug, type) VALUES ($1, $2, 'isA')
				ON CONFLICT (from_slug, to_slug, type) DO NOTHING
			`, dec.Slug, newTypeSlug)
			if e == nil {
				pool.Exec(ctx, `
					UPDATE nodes SET properties = properties || $2::jsonb
					WHERE slug = $1 AND type = 'Entity'
				`, dec.Slug, fmt.Sprintf(`{"entity_class": %q}`, dec.EntityType))
				retyped++
			}
		}
	}

	return typesCreated, retyped, dropped, nil
}
