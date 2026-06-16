package main

import (
	"encoding/json"
	"testing"
)

// --- MRR ---

func TestComputeMRR_PerfectRank(t *testing.T) {
	// All required columns found at rank 1.
	rankings := map[string]int{
		"col-a": 1,
		"col-b": 1,
	}
	mrr := computeMRR([]string{"col-a", "col-b"}, rankings)
	if mrr != 1.0 {
		t.Errorf("expected MRR 1.0 for all rank-1, got %.4f", mrr)
	}
}

func TestComputeMRR_MixedRanks(t *testing.T) {
	// col-a at rank 1 (1/1=1.0), col-b at rank 3 (1/3=0.333)
	rankings := map[string]int{
		"col-a": 1,
		"col-b": 3,
	}
	mrr := computeMRR([]string{"col-a", "col-b"}, rankings)
	expected := (1.0 + 1.0/3.0) / 2.0
	if diff := mrr - expected; diff > 0.001 || diff < -0.001 {
		t.Errorf("expected MRR %.4f, got %.4f", expected, mrr)
	}
}

func TestComputeMRR_MissingColumn(t *testing.T) {
	// col-a found at rank 1, col-b not found (contributes 0).
	rankings := map[string]int{
		"col-a": 1,
	}
	mrr := computeMRR([]string{"col-a", "col-b"}, rankings)
	expected := (1.0 + 0.0) / 2.0
	if diff := mrr - expected; diff > 0.001 || diff < -0.001 {
		t.Errorf("expected MRR %.4f, got %.4f", expected, mrr)
	}
}

func TestComputeMRR_Empty(t *testing.T) {
	mrr := computeMRR([]string{}, nil)
	if mrr != 0.0 {
		t.Errorf("expected MRR 0.0 for empty required, got %.4f", mrr)
	}
}

// --- Recall@K ---

func TestComputeRecallAtK_AllFound(t *testing.T) {
	rankings := map[string]int{"col-a": 1, "col-b": 2}
	recall := computeRecallAtK([]string{"col-a", "col-b"}, rankings, 2)
	if recall != 1.0 {
		t.Errorf("expected recall@2 = 1.0, got %.4f", recall)
	}
}

func TestComputeRecallAtK_PartialFound(t *testing.T) {
	rankings := map[string]int{"col-a": 1, "col-b": 5}
	recall := computeRecallAtK([]string{"col-a", "col-b"}, rankings, 2)
	if recall != 0.5 {
		t.Errorf("expected recall@2 = 0.5, got %.4f", recall)
	}
}

func TestComputeRecallAtK_NoneFound(t *testing.T) {
	rankings := map[string]int{}
	recall := computeRecallAtK([]string{"col-a", "col-b"}, rankings, 5)
	if recall != 0.0 {
		t.Errorf("expected recall@5 = 0.0, got %.4f", recall)
	}
}

// --- Trace parsing ---

func TestExtractSearchResults_ParsesCurlResponse(t *testing.T) {
	// Simulate a trace: assistant makes a curl to search, user returns JSON response.
	searchResponse := map[string]any{
		"results": []map[string]any{
			{"slug": "col-hr-events-is-active", "score": 2.5},
			{"slug": "col-hr-events-is-on-payroll", "score": 1.8},
			{"slug": "col-hr-events-is-people-manager", "score": 1.2},
		},
	}
	respJSON, _ := json.Marshal(searchResponse)

	trace := []TraceEvent{
		{
			Type: "assistant",
			Message: mustJSON(map[string]any{
				"content": []map[string]any{
					{
						"type":  "tool_use",
						"name":  "Bash",
						"input": map[string]any{"command": "curl 'http://localhost:8091/api/v1/concepts/col-hr-events-is-active/search?q=active+manager&limit=5'"},
					},
				},
			}),
		},
		{
			Type: "user",
			ToolUseResult: &struct {
				Stdout string `json:"stdout"`
				Stderr string `json:"stderr"`
			}{Stdout: string(respJSON)},
		},
	}

	searches := extractSearchResults(trace)
	if len(searches) != 1 {
		t.Fatalf("expected 1 search result set, got %d", len(searches))
	}
	if len(searches[0].Slugs) != 3 {
		t.Fatalf("expected 3 slugs, got %d", len(searches[0].Slugs))
	}
	if searches[0].Slugs[0] != "col-hr-events-is-active" {
		t.Errorf("expected first slug 'col-hr-events-is-active', got %q", searches[0].Slugs[0])
	}
	if searches[0].Query != "active manager" {
		t.Errorf("expected query 'active manager', got %q", searches[0].Query)
	}
}

func TestExtractSearchResults_CapturesEmptyResults(t *testing.T) {
	searchResponse := map[string]any{"results": nil, "total": 0}
	respJSON, _ := json.Marshal(searchResponse)

	trace := []TraceEvent{
		{
			Type: "assistant",
			Message: mustJSON(map[string]any{
				"content": []map[string]any{
					{
						"type":  "tool_use",
						"name":  "Bash",
						"input": map[string]any{"command": "curl 'http://localhost:8091/api/v1/concepts/col-x/search?q=nothing&domain=hr_events&limit=3'"},
					},
				},
			}),
		},
		{
			Type: "user",
			ToolUseResult: &struct {
				Stdout string `json:"stdout"`
				Stderr string `json:"stderr"`
			}{Stdout: string(respJSON)},
		},
	}

	searches := extractSearchResults(trace)
	if len(searches) != 1 {
		t.Fatalf("expected 1 search (even with empty results), got %d", len(searches))
	}
	if searches[0].Query != "nothing" {
		t.Errorf("expected query 'nothing', got %q", searches[0].Query)
	}
	if searches[0].Domain != "hr_events" {
		t.Errorf("expected domain 'hr_events', got %q", searches[0].Domain)
	}
	if len(searches[0].Slugs) != 0 {
		t.Errorf("expected 0 slugs, got %d", len(searches[0].Slugs))
	}
}

func TestParseSearchURL(t *testing.T) {
	tests := []struct {
		cmd          string
		expectQuery  string
		expectDomain string
	}{
		{
			cmd:          "curl 'http://localhost:8091/api/v1/concepts/col-x/search?q=active+employee&domain=hr_events&limit=3'",
			expectQuery:  "active employee",
			expectDomain: "hr_events",
		},
		{
			cmd:          "curl -s 'http://localhost:8091/api/v1/concepts/col-x/search?q=SLA+breach&limit=5'",
			expectQuery:  "SLA breach",
			expectDomain: "",
		},
	}
	for _, tt := range tests {
		q, d := parseSearchURL(tt.cmd)
		if q != tt.expectQuery {
			t.Errorf("query: got %q, want %q", q, tt.expectQuery)
		}
		if d != tt.expectDomain {
			t.Errorf("domain: got %q, want %q", d, tt.expectDomain)
		}
	}
}

func TestExtractResolves_ParsesCurlToConceptSlug(t *testing.T) {
	trace := []TraceEvent{
		{
			Type: "assistant",
			Message: mustJSON(map[string]any{
				"content": []map[string]any{
					{
						"type":  "tool_use",
						"name":  "Bash",
						"input": map[string]any{"command": "curl 'http://localhost:8091/api/v1/concepts/col-hr-events-is-active'"},
					},
				},
			}),
		},
		{
			Type: "assistant",
			Message: mustJSON(map[string]any{
				"content": []map[string]any{
					{
						"type":  "tool_use",
						"name":  "Bash",
						"input": map[string]any{"command": "curl 'http://localhost:8091/api/v1/concepts/col-hr-events-is-manager'"},
					},
				},
			}),
		},
	}

	resolves := extractResolves(trace)
	if len(resolves) != 2 {
		t.Fatalf("expected 2 resolves, got %d", len(resolves))
	}
	if resolves[0] != "col-hr-events-is-active" {
		t.Errorf("expected first resolve 'col-hr-events-is-active', got %q", resolves[0])
	}
}

// --- Hops ---

func TestComputeHops_FirstSearchFindsColumn(t *testing.T) {
	searches := []SearchResultSet{
		{CallIndex: 0, Slugs: []string{"col-a", "col-b"}},
	}
	resolves := []ResolveCall{
		{CallIndex: 1, Slug: "col-a"},
	}

	hops := computeHops([]string{"col-a", "col-b"}, searches, resolves)
	if hops["col-a"] != 0 {
		t.Errorf("expected col-a found at hop 0 (first search), got %d", hops["col-a"])
	}
	if hops["col-b"] != 0 {
		t.Errorf("expected col-b found at hop 0 (first search), got %d", hops["col-b"])
	}
}

func TestComputeHops_ColumnNeverFound(t *testing.T) {
	searches := []SearchResultSet{
		{CallIndex: 0, Slugs: []string{"col-x"}},
	}

	hops := computeHops([]string{"col-a"}, searches, nil)
	if _, found := hops["col-a"]; found {
		t.Error("expected col-a to not be in hops map (never found)")
	}
}

// --- Confusion ---

func TestDetectConfusion_FindsConfusingColumnInSQL(t *testing.T) {
	trace := []TraceEvent{
		{
			Type: "assistant",
			Message: mustJSON(map[string]any{
				"content": []map[string]any{
					{
						"type":  "tool_use",
						"name":  "Bash",
						"input": map[string]any{"command": "sqlite3 db.sqlite \"SELECT COUNT(*) FROM hr_events WHERE mgr_flg_b = 1\""},
					},
				},
			}),
		},
	}

	// mgr_flg_b is the confusing column (is_manager, not is_people_manager)
	confused := detectConfusion(trace, []string{"col-hr-events-is-manager"}, map[string]string{
		"col-hr-events-is-manager": "mgr_flg_b",
	})
	if len(confused) != 1 {
		t.Fatalf("expected 1 confused column, got %d", len(confused))
	}
	if confused[0] != "col-hr-events-is-manager" {
		t.Errorf("expected col-hr-events-is-manager, got %q", confused[0])
	}
}

func TestDetectConfusion_NoConfusion(t *testing.T) {
	trace := []TraceEvent{
		{
			Type: "assistant",
			Message: mustJSON(map[string]any{
				"content": []map[string]any{
					{
						"type":  "tool_use",
						"name":  "Bash",
						"input": map[string]any{"command": "sqlite3 db.sqlite \"SELECT COUNT(*) FROM hr_events WHERE mgr_flg_a = 1\""},
					},
				},
			}),
		},
	}

	confused := detectConfusion(trace, []string{"col-hr-events-is-manager"}, map[string]string{
		"col-hr-events-is-manager": "mgr_flg_b",
	})
	if len(confused) != 0 {
		t.Fatalf("expected 0 confused columns, got %d", len(confused))
	}
}

// --- Full analyzeRetrieval ---

func TestAnalyzeRetrieval_IntegrationSmoke(t *testing.T) {
	searchResp, _ := json.Marshal(map[string]any{
		"results": []map[string]any{
			{"slug": "col-hr-events-is-people-manager"},
			{"slug": "col-hr-events-is-active"},
			{"slug": "col-hr-events-is-manager"},
		},
	})

	trace := []TraceEvent{
		{
			Type: "assistant",
			Message: mustJSON(map[string]any{
				"content": []map[string]any{
					{"type": "tool_use", "name": "Bash", "input": map[string]any{
						"command": "curl 'http://localhost:8091/api/v1/concepts/col-hr-events-is-people-manager/search?q=active+manager'",
					}},
				},
			}),
		},
		{
			Type: "user",
			ToolUseResult: &struct {
				Stdout string `json:"stdout"`
				Stderr string `json:"stderr"`
			}{Stdout: string(searchResp)},
		},
		{
			Type: "assistant",
			Message: mustJSON(map[string]any{
				"content": []map[string]any{
					{"type": "tool_use", "name": "Bash", "input": map[string]any{
						"command": "sqlite3 db.sqlite \"SELECT COUNT(*) FROM hr_events WHERE mgr_flg_a = 1 AND actv_flg = 1\"",
					}},
				},
			}),
		},
	}

	required := []string{"col-hr-events-is-people-manager", "col-hr-events-is-active"}
	confusing := []string{"col-hr-events-is-manager"}
	colMap := map[string]string{"col-hr-events-is-manager": "mgr_flg_b"}

	metrics := analyzeRetrieval(trace, required, confusing, colMap)

	if metrics.MRR == 0 {
		t.Error("expected non-zero MRR")
	}
	if metrics.RecallAt2 != 1.0 {
		t.Errorf("expected recall@2 = 1.0 (both in top 2), got %.4f", metrics.RecallAt2)
	}
	if metrics.TotalSearchCalls != 1 {
		t.Errorf("expected 1 search call, got %d", metrics.TotalSearchCalls)
	}
	if len(metrics.Searches) != 1 {
		t.Fatalf("expected 1 search detail, got %d", len(metrics.Searches))
	}
	if metrics.Searches[0].Query != "active manager" {
		t.Errorf("expected search query 'active manager', got %q", metrics.Searches[0].Query)
	}
	if len(metrics.Searches[0].Slugs) != 3 {
		t.Errorf("expected 3 slugs in search detail, got %d", len(metrics.Searches[0].Slugs))
	}
}

// --- Helpers ---

func mustJSON(v any) json.RawMessage {
	data, err := json.Marshal(v)
	if err != nil {
		panic(err)
	}
	return data
}
