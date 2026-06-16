package classify

import (
	"context"
	"encoding/json"
	"os"
	"sort"
	"strings"
	"testing"
	"time"
)

// TestDistillFull_Live runs the full distill pipeline: load from graph, classify, sub-curate, apply.
func TestDistillFull_Live(t *testing.T) {
	pool := connectDB(t)
	defer pool.Close()
	distiller := buildDistiller(t)
	distiller.cfg.BatchSize = 40
	distiller.cfg.SubCurateThreshold = 50
	distiller.cfg.MinBucketSize = 10
	distiller.cfg.MaxDepth = 3

	ctx := context.Background()

	t.Log("loading entities with graph context...")
	start := time.Now()
	entities, err := LoadEntitiesFromGraph(ctx, pool, 5)
	if err != nil {
		t.Fatalf("load entities: %v", err)
	}
	t.Logf("loaded %d entities in %v", len(entities), time.Since(start))

	// Log graph topology stats.
	var totalDegree, maxDegree, withNeighbors int
	for _, e := range entities {
		totalDegree += e.Degree
		if e.Degree > maxDegree {
			maxDegree = e.Degree
		}
		if len(e.Neighbors) > 0 {
			withNeighbors++
		}
	}
	t.Logf("graph stats: avg_degree=%.1f, max_degree=%d, with_neighbors=%d",
		float64(totalDegree)/float64(len(entities)), maxDegree, withNeighbors)

	// Run full distill.
	t.Log("\nrunning distill...")
	start = time.Now()
	result, allDecisions, err := distiller.DistillDryRun(ctx, entities)
	if err != nil {
		t.Fatalf("distill: %v", err)
	}
	t.Logf("distill complete in %v", time.Since(start))

	t.Log("\n=== DISTILL RESULTS ===")
	t.Logf("Subjects reviewed: %d", result.SubjectsReviewed)
	t.Logf("Kept: %d, Dropped: %d", result.Kept, result.Dropped)
	t.Logf("Entity types: %d", len(result.NewEntityTypes))

	type typeCount struct {
		name  string
		count int
	}
	var sorted []typeCount
	for name, count := range result.NewEntityTypes {
		sorted = append(sorted, typeCount{name, count})
	}
	sort.Slice(sorted, func(i, j int) bool { return sorted[i].count > sorted[j].count })
	for _, tc := range sorted {
		t.Logf("  %-30s %d", tc.name, tc.count)
	}

	// Save decisions.
	saveDecisions(t, "/tmp/distill-decisions.json", allDecisions, result)

	// Apply to graph.
	t.Log("\napplying decisions to graph...")
	applyStart := time.Now()
	typesCreated, retyped, dropped, applyErr := ApplyDistillDecisions(ctx, pool, allDecisions)
	if applyErr != nil {
		t.Fatalf("apply: %v", applyErr)
	}
	t.Logf("applied in %v: %d types created, %d retyped, %d dropped",
		time.Since(applyStart), typesCreated, retyped, dropped)
}

// TestApplySavedDecisions loads decisions from /tmp/distill-decisions.json and applies them.
func TestApplySavedDecisions(t *testing.T) {
	pool := connectDB(t)
	defer pool.Close()
	ctx := context.Background()

	data, err := os.ReadFile("/tmp/distill-decisions.json")
	if err != nil {
		t.Fatalf("read decisions file: %v", err)
	}

	var parsed struct {
		Decisions []DistillDecision `json:"decisions"`
		Result    *DistillResult    `json:"result"`
	}
	if err := json.Unmarshal(data, &parsed); err != nil {
		t.Fatalf("parse decisions: %v", err)
	}
	t.Logf("loaded %d decisions (kept=%d, dropped=%d)", len(parsed.Decisions), parsed.Result.Kept, parsed.Result.Dropped)

	t.Log("applying decisions to graph...")
	start := time.Now()
	typesCreated, retyped, dropped, applyErr := ApplyDistillDecisions(ctx, pool, parsed.Decisions)
	if applyErr != nil {
		t.Fatalf("apply: %v", applyErr)
	}
	t.Logf("applied in %v: %d types created, %d retyped, %d dropped",
		time.Since(start), typesCreated, retyped, dropped)
}

// TestSubCurate_Live loads first-pass decisions, runs sub-curation, then applies.
func TestSubCurate_Live(t *testing.T) {
	pool := connectDB(t)
	defer pool.Close()
	distiller := buildDistiller(t)
	distiller.cfg.SubCurateThreshold = 50
	distiller.cfg.MinBucketSize = 10
	distiller.cfg.MaxDepth = 3
	ctx := context.Background()

	data, err := os.ReadFile("/tmp/distill-decisions.json")
	if err != nil {
		t.Fatalf("read decisions file: %v", err)
	}
	var parsed struct {
		Decisions []DistillDecision `json:"decisions"`
	}
	if err := json.Unmarshal(data, &parsed); err != nil {
		t.Fatalf("parse decisions: %v", err)
	}
	t.Logf("loaded %d first-pass decisions", len(parsed.Decisions))

	entities, err := LoadEntitiesFromGraph(ctx, pool, 5)
	if err != nil {
		t.Fatalf("load entities: %v", err)
	}
	t.Logf("loaded %d entities with graph context", len(entities))

	t.Log("running sub-curation...")
	start := time.Now()
	allDecisions := distiller.SubCurate(ctx, entities, parsed.Decisions, 0)
	t.Logf("sub-curation complete in %v", time.Since(start))

	result := &DistillResult{NewEntityTypes: map[string]int{}}
	for _, dec := range allDecisions {
		result.SubjectsReviewed++
		if strings.EqualFold(dec.EntityType, "irrelevant") {
			result.Dropped++
		} else {
			result.Kept++
			result.NewEntityTypes[dec.EntityType]++
		}
	}

	t.Log("\n=== FINAL RESULTS ===")
	t.Logf("Kept: %d, Dropped: %d, Types: %d", result.Kept, result.Dropped, len(result.NewEntityTypes))
	type typeCount struct {
		name  string
		count int
	}
	var sorted []typeCount
	for name, count := range result.NewEntityTypes {
		sorted = append(sorted, typeCount{name, count})
	}
	sort.Slice(sorted, func(i, j int) bool { return sorted[i].count > sorted[j].count })
	for _, tc := range sorted {
		t.Logf("  %-30s %d", tc.name, tc.count)
	}

	saveDecisions(t, "/tmp/distill-decisions-subcurated.json", allDecisions, result)

	t.Log("\napplying decisions to graph...")
	applyStart := time.Now()
	typesCreated, retyped, dropped, applyErr := ApplyDistillDecisions(ctx, pool, allDecisions)
	if applyErr != nil {
		t.Fatalf("apply: %v", applyErr)
	}
	t.Logf("applied in %v: %d types created, %d retyped, %d dropped",
		time.Since(applyStart), typesCreated, retyped, dropped)
}

func saveDecisions(t *testing.T, path string, decisions []DistillDecision, result *DistillResult) {
	t.Helper()
	data := map[string]any{
		"result":    result,
		"decisions": decisions,
	}
	b, err := json.MarshalIndent(data, "", "  ")
	if err != nil {
		t.Logf("warning: failed to marshal decisions: %v", err)
		return
	}
	if err := os.WriteFile(path, b, 0644); err != nil {
		t.Logf("warning: failed to write decisions file: %v", err)
		return
	}
	t.Logf("decisions saved to %s", path)
}
