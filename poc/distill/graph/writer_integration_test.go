package graph

import (
	"context"
	"encoding/json"
	"os"
	"testing"

	"github.com/collibra/distill/extract"
	"github.com/collibra/distill/schema"
)

const testProject = "test-writer-integration"

func newTestWriter(t *testing.T) *Writer {
	t.Helper()
	dbURL := os.Getenv("CE_DATABASE_URL")
	if dbURL == "" {
		t.Skip("CE_DATABASE_URL not set")
	}
	ctx := context.Background()
	w, err := NewWriter(ctx, dbURL, testProject)
	if err != nil {
		t.Fatalf("new writer: %v", err)
	}
	t.Cleanup(func() {
		cleanProject(ctx, w)
		w.Close()
	})
	if err := w.EnsureProject(ctx, "test", "integration test project", nil); err != nil {
		t.Fatalf("ensure project: %v", err)
	}
	return w
}

func cleanProject(ctx context.Context, w *Writer) {
	w.pool.Exec(ctx, `DELETE FROM edges WHERE from_slug IN (SELECT slug FROM nodes WHERE project_id = $1)`, testProject)
	w.pool.Exec(ctx, `DELETE FROM edges WHERE to_slug IN (SELECT slug FROM nodes WHERE project_id = $1)`, testProject)
	w.pool.Exec(ctx, `DELETE FROM vectors WHERE slug IN (SELECT slug FROM nodes WHERE project_id = $1)`, testProject)
	w.pool.Exec(ctx, `DELETE FROM nodes WHERE project_id = $1`, testProject)
	w.pool.Exec(ctx, `DELETE FROM projects WHERE id = $1`, testProject)
}

func TestWriteEntity_Integration(t *testing.T) {
	w := newTestWriter(t)
	ctx := context.Background()

	sourceFile := "/data/test-doc.md"
	w.EnsureDocument(ctx, sourceFile)

	concept := extract.Concept{
		Name:       "Monthly Recurring Revenue",
		Definition: "Sum of all recurring subscription charges per month",
		Domain:     "billing",
		Aliases:    extract.FlexStrings{"MRR", "monthly rev"},
		Properties: map[string]any{"formula": "SUM(amount)", "tables": "billing_snapshot"},
	}

	if err := w.WriteEntity(ctx, concept, sourceFile); err != nil {
		t.Fatalf("write entity: %v", err)
	}

	// Verify entity node exists.
	var propsRaw []byte
	err := w.pool.QueryRow(ctx,
		`SELECT properties FROM nodes WHERE slug = $1 AND type = 'Entity' AND project_id = $2`,
		makeSlug(concept.Name), testProject,
	).Scan(&propsRaw)
	if err != nil {
		t.Fatalf("query entity: %v", err)
	}

	var props map[string]any
	json.Unmarshal(propsRaw, &props)
	if props["name"] != "Monthly Recurring Revenue" {
		t.Errorf("name = %v", props["name"])
	}
	if props["formula"] != "SUM(amount)" {
		t.Errorf("formula = %v", props["formula"])
	}

	// Verify evidence node was created.
	var evCount int
	w.pool.QueryRow(ctx,
		`SELECT count(*) FROM edges WHERE from_slug = $1 AND type = 'hasEvidence'`,
		makeSlug(concept.Name),
	).Scan(&evCount)
	if evCount == 0 {
		t.Error("expected hasEvidence edge")
	}
}

func TestWriteEntity_Upsert_Integration(t *testing.T) {
	w := newTestWriter(t)
	ctx := context.Background()

	w.EnsureDocument(ctx, "/data/doc1.md")
	w.EnsureDocument(ctx, "/data/doc2.md")

	c1 := extract.Concept{
		Name:       "Churn Rate",
		Definition: "Rate of customer loss",
		Aliases:    extract.FlexStrings{"churn"},
		Properties: map[string]any{},
	}
	if err := w.WriteEntity(ctx, c1, "/data/doc1.md"); err != nil {
		t.Fatalf("write first: %v", err)
	}

	c2 := extract.Concept{
		Name:       "Churn Rate",
		Definition: "Percentage of customers who cancel their subscription within a period",
		Aliases:    extract.FlexStrings{"churn", "attrition rate"},
		Properties: map[string]any{"formula": "lost / total"},
	}
	if err := w.WriteEntity(ctx, c2, "/data/doc2.md"); err != nil {
		t.Fatalf("write second: %v", err)
	}

	// Should have upserted — one entity, longer definition wins.
	var propsRaw []byte
	err := w.pool.QueryRow(ctx,
		`SELECT properties FROM nodes WHERE slug = $1 AND project_id = $2`,
		makeSlug("Churn Rate"), testProject,
	).Scan(&propsRaw)
	if err != nil {
		t.Fatalf("query: %v", err)
	}
	var props map[string]any
	json.Unmarshal(propsRaw, &props)
	if props["formula"] != "lost / total" {
		t.Errorf("expected formula from second write, got %v", props["formula"])
	}
}

func TestEnsureEntityType_Integration(t *testing.T) {
	w := newTestWriter(t)
	ctx := context.Background()

	slug := "test-metric-" + testProject
	if err := w.EnsureEntityType(ctx, slug, "TestMetric", "A test business measure"); err != nil {
		t.Fatalf("ensure entity type: %v", err)
	}

	var typ string
	err := w.pool.QueryRow(ctx,
		`SELECT type FROM nodes WHERE slug = $1 AND project_id = $2`, slug, testProject,
	).Scan(&typ)
	if err != nil {
		t.Fatalf("query: %v", err)
	}
	if typ != "EntityType" {
		t.Errorf("type = %q, want EntityType", typ)
	}
}

func TestEnsureDocument_Integration(t *testing.T) {
	w := newTestWriter(t)
	ctx := context.Background()

	slug, err := w.EnsureDocument(ctx, "/data/reports/q1.md")
	if err != nil {
		t.Fatalf("ensure document: %v", err)
	}
	if slug == "" {
		t.Fatal("empty slug")
	}

	var typ string
	err = w.pool.QueryRow(ctx,
		`SELECT type FROM nodes WHERE slug = $1 AND project_id = $2`, slug, testProject,
	).Scan(&typ)
	if err != nil {
		t.Fatalf("query: %v", err)
	}
	if typ != "Document" {
		t.Errorf("type = %q, want Document", typ)
	}
}

func TestListExistingEntities_Integration(t *testing.T) {
	w := newTestWriter(t)
	ctx := context.Background()

	for _, name := range []string{"Alpha", "Beta", "Gamma"} {
		w.WriteEntity(ctx, extract.Concept{
			Name:       name,
			Definition: name + " entity",
			Aliases:    extract.FlexStrings{name},
			Properties: map[string]any{},
		}, "")
	}

	names, err := w.ListExistingEntities(ctx)
	if err != nil {
		t.Fatalf("list: %v", err)
	}
	if len(names) < 3 {
		t.Errorf("expected at least 3 entities, got %d", len(names))
	}
}

func TestLinkEntities_Integration(t *testing.T) {
	w := newTestWriter(t)
	ctx := context.Background()

	// Create two entities where one references the other by name.
	w.WriteEntity(ctx, extract.Concept{
		Name:       "Revenue",
		Definition: "Total revenue from sales",
		Aliases:    extract.FlexStrings{"revenue"},
		Properties: map[string]any{},
	}, "")
	w.WriteEntity(ctx, extract.Concept{
		Name:       "Monthly Revenue Report",
		Definition: "A report that tracks Revenue over time",
		Aliases:    extract.FlexStrings{"monthly report"},
		Properties: map[string]any{},
	}, "")

	linked, err := w.LinkEntities(ctx, nil)
	if err != nil {
		t.Fatalf("link: %v", err)
	}
	// "Monthly Revenue Report" definition contains "Revenue", so should create at least one edge.
	if linked == 0 {
		t.Error("expected at least one text-match edge")
	}
}

func TestLinkEntities_WithOntology_Integration(t *testing.T) {
	w := newTestWriter(t)
	ctx := context.Background()

	// Create entities and type them.
	w.WriteEntity(ctx, extract.Concept{
		Name: "Degradation Rate", Definition: "Annual panel degradation", Aliases: extract.FlexStrings{"degradation"},
		Properties: map[string]any{},
	}, "")
	w.WriteEntity(ctx, extract.Concept{
		Name: "panels_monthly", Definition: "Table storing Degradation Rate measurements", Aliases: extract.FlexStrings{"panels table"},
		Properties: map[string]any{},
	}, "")

	// Create entity types + isA edges.
	metricSlug := "test-metric-link-" + testProject
	tableSlug := "test-table-link-" + testProject
	w.EnsureEntityType(ctx, metricSlug, "Metric", "A business measure")
	w.EnsureEntityType(ctx, tableSlug, "Table", "A database table")
	w.pool.Exec(ctx, `INSERT INTO edges (from_slug, to_slug, type, properties) VALUES ($1, $2, 'isA', '{}') ON CONFLICT DO NOTHING`, makeSlug("Degradation Rate"), metricSlug)
	w.pool.Exec(ctx, `INSERT INTO edges (from_slug, to_slug, type, properties) VALUES ($1, $2, 'isA', '{}') ON CONFLICT DO NOTHING`, makeSlug("panels_monthly"), tableSlug)

	linked, err := w.LinkEntities(ctx, schema.AnalyticsOntology)
	if err != nil {
		t.Fatalf("link: %v", err)
	}
	if linked == 0 {
		t.Error("expected text-match edges with ontology-aware types")
	}
}

func TestSummary_Integration(t *testing.T) {
	w := newTestWriter(t)
	ctx := context.Background()

	w.EnsureDocument(ctx, "/data/source.md")
	w.WriteEntity(ctx, extract.Concept{
		Name: "Widget", Definition: "A widget", Aliases: extract.FlexStrings{"widget"},
		Properties: map[string]any{},
	}, "/data/source.md")

	thingSlug := "test-thing-" + testProject
	w.EnsureEntityType(ctx, thingSlug, "Thing", "A generic thing")
	w.pool.Exec(ctx,
		`INSERT INTO edges (from_slug, to_slug, type, properties) VALUES ($1, $2, 'isA', '{}') ON CONFLICT DO NOTHING`,
		makeSlug("Widget"), thingSlug,
	)

	summary, err := w.Summary(ctx)
	if err != nil {
		t.Fatalf("summary: %v", err)
	}
	if summary.TotalEntities == 0 {
		t.Error("expected at least 1 entity")
	}
	if summary.TotalEvidence == 0 {
		t.Error("expected at least 1 evidence node")
	}
	if len(summary.EntityTypes) == 0 {
		t.Error("expected at least 1 entity type in summary")
	}
}
