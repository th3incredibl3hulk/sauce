package classify

import (
	"context"
	"os"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

func buildDistiller(t *testing.T) *Distiller {
	t.Helper()
	apiKey := os.Getenv("CE_LLM_API_KEY")
	if apiKey == "" {
		t.Skip("CE_LLM_API_KEY not set")
	}
	apiURL := os.Getenv("CE_LLM_API_URL")
	model := "gpt-4o-mini"
	if strings.HasPrefix(apiKey, "sk-ant-") {
		model = "claude-sonnet-4-20250514"
	}
	if apiURL == "" {
		if strings.HasPrefix(apiKey, "sk-ant-") {
			apiURL = "https://api.anthropic.com/v1/messages"
		} else {
			apiURL = "https://api.openai.com/v1/chat/completions"
		}
	}
	return NewDistiller(apiURL, apiKey, model, DefaultDistillConfig())
}

func connectDB(t *testing.T) *pgxpool.Pool {
	t.Helper()
	dbURL := os.Getenv("CE_DATABASE_URL")
	if dbURL == "" {
		t.Skip("CE_DATABASE_URL not set")
	}
	pool, err := pgxpool.New(context.Background(), dbURL)
	if err != nil {
		t.Fatalf("connect to db: %v", err)
	}
	return pool
}

// sampleEntities pulls a diverse sample from the DB: top entities per class.
func sampleEntities(ctx context.Context, pool *pgxpool.Pool, total, maxEvidence int) ([]EntitySummary, error) {
	perClass := total / 10
	if perClass < 2 {
		perClass = 2
	}

	rows, err := pool.Query(ctx, `
		WITH ranked AS (
			SELECT n.slug,
			       n.properties->>'name' as name,
			       n.properties->>'entity_class' as entity_class,
			       ROW_NUMBER() OVER (PARTITION BY n.properties->>'entity_class' ORDER BY
			         (SELECT count(*) FROM edges e WHERE e.from_slug = n.slug AND e.type = 'hasEvidence') DESC
			       ) as rn
			FROM nodes n
			WHERE n.type = 'Entity'
			  AND n.properties->>'entity_class' IS NOT NULL
		)
		SELECT slug, name, entity_class
		FROM ranked
		WHERE rn <= $1
		ORDER BY entity_class, rn
	`, perClass)
	if err != nil {
		return nil, err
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

	for i := range entities {
		evRows, err := pool.Query(ctx, `
			SELECT n.properties->>'statement'
			FROM edges e
			JOIN nodes n ON n.slug = e.to_slug
			WHERE e.from_slug = $1 AND e.type = 'hasEvidence'
			  AND n.properties->>'statement' IS NOT NULL
			LIMIT $2
		`, entities[i].Slug, maxEvidence)
		if err != nil {
			continue
		}
		for evRows.Next() {
			var stmt string
			if err := evRows.Scan(&stmt); err == nil && stmt != "" {
				entities[i].Evidence = append(entities[i].Evidence, stmt)
			}
		}
		evRows.Close()
	}

	return entities, nil
}

// TestDistillDryRun_Live runs the distiller against real DB data and a real LLM.
func TestDistillDryRun_Live(t *testing.T) {
	pool := connectDB(t)
	defer pool.Close()
	distiller := buildDistiller(t)

	ctx := context.Background()
	entities, err := sampleEntities(ctx, pool, 50, 5)
	if err != nil {
		t.Fatalf("sample entities: %v", err)
	}
	t.Logf("sampled %d entities", len(entities))
	for _, e := range entities {
		t.Logf("  [%s] %s (%d evidence)", e.EntityClass, e.Name, len(e.Evidence))
	}

	result, decisions, err := distiller.DistillDryRun(ctx, entities)
	if err != nil {
		t.Fatalf("distill: %v", err)
	}

	t.Logf("\n=== DISTILL RESULTS ===")
	t.Logf("Reviewed: %d, Kept: %d, Dropped: %d", result.SubjectsReviewed, result.Kept, result.Dropped)
	t.Logf("\nEntity types derived:")
	for typeName, count := range result.NewEntityTypes {
		t.Logf("  %s: %d", typeName, count)
	}

	t.Logf("\n=== DECISIONS ===")
	for _, dec := range decisions {
		t.Logf("  %-30s → %-20s (%s)", dec.Slug, dec.EntityType, dec.Reason)
	}

	if result.Kept == 0 {
		t.Error("expected at least some entities to be kept")
	}
	if result.Dropped == 0 {
		t.Error("expected at least some entities to be dropped")
	}
}

// TestDistillFacts_Live tests the in-pipeline DistillFacts path by building
// ExtractedFact slices from DB-sourced evidence.
func TestDistillFacts_Live(t *testing.T) {
	pool := connectDB(t)
	defer pool.Close()
	distiller := buildDistiller(t)

	ctx := context.Background()

	// Build ExtractedFact slice from a sample of real entities + evidence.
	entities, err := sampleEntities(ctx, pool, 30, 5)
	if err != nil {
		t.Fatalf("sample entities: %v", err)
	}

	var facts []ExtractedFact
	for _, e := range entities {
		for _, stmt := range e.Evidence {
			facts = append(facts, ExtractedFact{
				Fact: FactResult{
					Subject:     e.Name,
					SubjectType: e.EntityClass,
					Statement:   stmt,
					FactType:    "entity",
					Confidence:  0.9,
				},
			})
		}
	}
	t.Logf("built %d facts from %d entities", len(facts), len(entities))

	filtered, result, err := distiller.DistillFacts(ctx, facts)
	if err != nil {
		t.Fatalf("distill facts: %v", err)
	}

	t.Logf("\n=== DISTILL FACTS RESULTS ===")
	t.Logf("Subjects reviewed: %d, Kept: %d, Dropped: %d", result.SubjectsReviewed, result.Kept, result.Dropped)
	t.Logf("Facts kept: %d, Facts dropped: %d (of %d input)", result.FactsKept, result.FactsDropped, len(facts))
	t.Logf("\nEntity types:")
	for typeName, count := range result.NewEntityTypes {
		t.Logf("  %s: %d", typeName, count)
	}

	// Verify facts were retyped.
	retyped := 0
	for _, f := range filtered {
		// Check if SubjectType changed from the generic class to a use-case type.
		for _, e := range entities {
			if f.Fact.Subject == e.Name && f.Fact.SubjectType != e.EntityClass {
				retyped++
				break
			}
		}
	}
	t.Logf("Facts retyped: %d of %d kept", retyped, len(filtered))

	if len(filtered) == 0 {
		t.Error("expected some facts to survive distillation")
	}
	if result.FactsDropped == 0 {
		t.Error("expected some facts to be dropped")
	}
	if retyped == 0 {
		t.Error("expected some facts to be retyped with use-case-specific types")
	}
}

func TestSummarizeSubjects(t *testing.T) {
	facts := []ExtractedFact{
		{Fact: FactResult{Subject: "Alice", SubjectType: "person", Statement: "Alice is an engineer"}},
		{Fact: FactResult{Subject: "Alice", SubjectType: "person", Statement: "Alice works on infra"}},
		{Fact: FactResult{Subject: "alice", SubjectType: "person", Statement: "Alice joined in 2024"}},
		{Fact: FactResult{Subject: "Bob", SubjectType: "product", Statement: "Bob is a build tool"}},
	}

	summaries := SummarizeSubjects(facts, 5)

	if len(summaries) != 2 {
		t.Fatalf("expected 2 subjects, got %d", len(summaries))
	}

	// Should be sorted by fact count descending.
	if summaries[0].Name != "Alice" {
		t.Errorf("expected Alice first (3 facts), got %s", summaries[0].Name)
	}
	if summaries[0].FactCount != 3 {
		t.Errorf("expected Alice to have 3 facts, got %d", summaries[0].FactCount)
	}
	if len(summaries[0].Evidence) != 3 {
		t.Errorf("expected 3 evidence for Alice, got %d", len(summaries[0].Evidence))
	}
	if summaries[1].FactCount != 1 {
		t.Errorf("expected Bob to have 1 fact, got %d", summaries[1].FactCount)
	}
}
