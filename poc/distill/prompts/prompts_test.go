package prompts

import (
	"strings"
	"testing"

	"github.com/collibra/distill/schema"
)

func TestExtractionSystemPrompt_Default(t *testing.T) {
	got := ExtractionSystemPrompt(nil, "", "metrics, tables")
	assertContains(t, got, "metrics, tables")
	assertContains(t, got, "knowledge graph")
}

func TestExtractionSystemPrompt_WithIntent(t *testing.T) {
	got := ExtractionSystemPrompt(nil, "solar panel monitoring", "metrics, conditions")
	assertContains(t, got, "solar panel monitoring")
	assertContains(t, got, "metrics, conditions")
}

func TestExtractionSystemPrompt_WithBrief(t *testing.T) {
	bp := &BriefParams{
		UseCase: "analytics",
		Extract: []string{"KPIs", "metrics"},
		Ignore:  []string{"boilerplate"},
		Tags:    []BriefTag{{Name: "severity", Description: "Issue severity"}},
	}
	got := ExtractionSystemPrompt(bp, "", "")
	assertContains(t, got, "analytics")
	assertContains(t, got, "KPIs")
	assertContains(t, got, "boilerplate")
	assertContains(t, got, "severity")
}

func TestExtractionSystemPrompt_BriefOverridesIntent(t *testing.T) {
	bp := &BriefParams{
		UseCase: "analytics",
		Extract: []string{"KPIs"},
	}
	got := ExtractionSystemPrompt(bp, "this should be ignored", "types")
	assertContains(t, got, "analytics")
	if strings.Contains(got, "this should be ignored") {
		t.Error("brief should take precedence over intent")
	}
}

func TestExtractionUserPrompt_Default(t *testing.T) {
	got := ExtractionUserPrompt(schema.DefaultOntology, nil)
	assertContains(t, got, "extract domain-specific entities")
	assertContains(t, got, "RULES:")
}

func TestExtractionUserPrompt_WithBrief(t *testing.T) {
	bp := &BriefParams{
		UseCase:    "analytics",
		Extract:    []string{"KPIs"},
		DomainSlug: "analytics-eng",
		Tags:       []BriefTag{{Name: "impact", Description: "Business impact", Type: "string"}},
	}
	got := ExtractionUserPrompt(schema.DefaultOntology, bp)
	assertContains(t, got, "analytics-eng")
	assertContains(t, got, "impact")
}

func TestExtractionUserPrompt_WithExtractionRules(t *testing.T) {
	got := ExtractionUserPrompt(schema.AnalyticsOntology, nil)
	assertContains(t, got, "SQL metadata")
}

func TestBriefGenerationUserPrompt(t *testing.T) {
	got := BriefGenerationUserPrompt("solar monitoring", []string{"name", "definition"}, []string{"formula", "columns"})
	assertContains(t, got, "solar monitoring")
	assertContains(t, got, "name, definition")
	assertContains(t, got, "formula, columns")
}

func TestDistillUserPrompt(t *testing.T) {
	got := DistillUserPrompt("analytics engineering")
	assertContains(t, got, "analytics engineering")
	assertContains(t, got, "USE CASE:")
	assertContains(t, got, "decisions")
}

func TestSubCurateUserPrompt(t *testing.T) {
	got := SubCurateUserPrompt("analytics", "Metric")
	assertContains(t, got, "analytics")
	assertContains(t, got, "Metric")
	assertContains(t, got, "sub-type")
}

func TestEdgeClassificationFixedSystemPrompt(t *testing.T) {
	got := EdgeClassificationFixedSystemPrompt("- usesColumn: refs a column\n", "analytics")
	assertContains(t, got, "usesColumn")
	assertContains(t, got, "analytics")
}

func TestEdgeClassificationFixedSystemPrompt_NoUseCase(t *testing.T) {
	got := EdgeClassificationFixedSystemPrompt("- usesColumn: refs a column\n", "")
	assertContains(t, got, "usesColumn")
	if strings.Contains(got, "Use case:") {
		t.Error("should not include use case line when empty")
	}
}

func TestOntologyDesignUserPrompt(t *testing.T) {
	got := OntologyDesignUserPrompt("solar ops", "ENTITIES:\n- panel\n")
	assertContains(t, got, "solar ops")
	assertContains(t, got, "panel")
}

func TestOntologyDesignUserPrompt_NoUseCase(t *testing.T) {
	got := OntologyDesignUserPrompt("", "ENTITIES:\n")
	if strings.Contains(got, "USE CASE:") {
		t.Error("should not include USE CASE block when empty")
	}
}

func TestEntityClassificationUserPrompt(t *testing.T) {
	got := EntityClassificationUserPrompt("- Metric: a measure\n", "- [mrr] MRR: revenue\n")
	assertContains(t, got, "Metric")
	assertContains(t, got, "mrr")
}

func TestOntologyRefinementUserPrompt(t *testing.T) {
	got := OntologyRefinementUserPrompt("analytics", "ENTITY TYPES:\n## Metric\n")
	assertContains(t, got, "analytics")
	assertContains(t, got, "SEARCH")
	assertContains(t, got, "TRAVERSE")
}

func TestEdgeClassificationDiscoverySystemPrompt(t *testing.T) {
	got := EdgeClassificationDiscoverySystemPrompt("analytics")
	assertContains(t, got, "analytics")
	assertContains(t, got, "edge_type")
}

func TestEdgeClassificationDiscoverySystemPrompt_NoUseCase(t *testing.T) {
	got := EdgeClassificationDiscoverySystemPrompt("")
	if strings.Contains(got, "Use case:") {
		t.Error("should not include use case when empty")
	}
}

func assertContains(t *testing.T, s, substr string) {
	t.Helper()
	if !strings.Contains(s, substr) {
		t.Errorf("expected output to contain %q, got:\n%s", substr, s[:min(len(s), 200)])
	}
}
